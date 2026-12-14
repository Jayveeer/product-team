#!/usr/bin/env bash
# Lead's check after pt-designer (run from the project root).
#
# Usage: pt-design-check.sh <spec_sha>
#   <spec_sha>: the commit the lead recorded as state.json `spec_sha` (the
#   "spec" commit, moved only when the lead commits a planner change).
# Checks:
#   spec.md   The planner part is exactly the spec at <spec_sha> (that file
#             cut before its "## Design acceptance criteria" heading, if any):
#             no line changed, removed or inserted, staged or committed or not.
#             Every line after it matches
#             ^(## Design acceptance criteria|- D-[0-9]+ \[phase [0-9]+\]: .*|[[:space:]]*)$
#             with exactly one such heading and at least one D-n line; a D-n
#             line may not carry an AC id or a "PRD-n n/a" (those are the
#             planner's, approved at Gate 1).
#   design.md The 12 pt-designer headings; "## Direction" has a
#             "Specific to this client:" line and "Signature elements:" with
#             at least 2 "- " items; no "FAIL" anywhere (contrast table).
#   design-tokens.css  No `//` URL (http, https or protocol-relative) and no
#             @import outside /* comments */.
# Exit: 0 ok; 1 problems ("pt-design-check: ..." lines on stdout); 2 usage.
# bash 3.2 / BSD userland.

sha="$1"
if [ -z "$sha" ]; then
  echo "usage: pt-design-check.sh <spec_sha>" >&2
  exit 2
fi
spec=.product-team/spec.md
design=.product-team/design.md
tokens=.product-team/design-tokens.css
HEAD_RE='^## Design acceptance criteria$'
TAIL_RE='^(## Design acceptance criteria|- D-[0-9]+ \[phase [0-9]+\]: .*|[[:space:]]*)$'

base="$(git show "$sha:$spec" 2>/dev/null)" || {
  echo "pt-design-check: no $spec at commit '$sha' (record spec_sha from the \"spec\" commit)" >&2
  exit 2
}

n=0
bad() { echo "pt-design-check: $1"; n=$((n + 1)); }

# --- spec.md ---------------------------------------------------------------
if [ ! -f "$spec" ]; then
  bad "$spec missing"
else
  # Planner part: the spec at spec_sha up to (not including) the heading.
  basef="$(mktemp "${TMPDIR:-/tmp}/pt-dc.XXXXXX")"
  printf '%s\n' "$base" | awk -v re="$HEAD_RE" '$0 ~ re { exit } { print }' >"$basef"
  # Trailing blank lines of the planner part may move into the design part.
  while [ -s "$basef" ] && [ -z "$(tail -n 1 "$basef")" ]; do
    sed -i '' '$d' "$basef"
  done
  bn="$(wc -l <"$basef" | tr -d ' ')"
  diffline="$(awk 'NR == FNR { b[FNR] = $0; nb = FNR; next }
    FNR <= nb && $0 != b[FNR] { print FNR; done = 1; exit }
    END { if (!done && FNR < nb) print FNR + 1 }' "$basef" "$spec")"
  if [ -n "$diffline" ]; then
    bad "$spec line $diffline differs from the planner's spec at $sha (only appending the Design acceptance criteria section is allowed)"
  else
    extra="$(tail -n "+$((bn + 1))" "$spec" | grep -nvE "$TAIL_RE" | head -n 5)"
    while IFS= read -r l; do
      [ -n "$l" ] && bad "$spec line $((bn + ${l%%:*})) is not allowed after the planner's spec: ${l#*:}"
    done <<EOF
$extra
EOF
    smug="$(tail -n "+$((bn + 1))" "$spec" | grep -nE '^- D-[0-9]+' | grep -E 'PRD-[0-9]+ n/a|AC-[0-9]+' | head -n 5)"
    while IFS= read -r l; do
      [ -n "$l" ] && bad "$spec line $((bn + ${l%%:*})): a D-n line may not name an AC-n or a PRD-n n/a (planner's, approved at Gate 1): ${l#*:}"
    done <<EOF
$smug
EOF
  fi
  rm -f "$basef"
  h="$(grep -cE "$HEAD_RE" "$spec")"
  [ "$h" = 1 ] || bad "$spec must have exactly one '## Design acceptance criteria' heading (found $h)"
  grep -qE '^- D-[0-9]+ \[phase [0-9]+\]: ' "$spec" || bad "$spec has no '- D-n [phase n]: ...' criterion"
fi

# --- design.md -------------------------------------------------------------
if [ ! -f "$design" ]; then
  bad "$design missing"
else
  for hd in Direction "Laws applied" Type "Colour and contrast" "Spacing and grid" "Layout per breakpoint" \
    "Components and states" Motion "Imagery and icons" "User journeys" "UX copy rules" "Proposals for Jayveer"; do
    grep -qx "## $hd" "$design" || bad "$design is missing the heading '## $hd'"
  done
  dir="$(awk '/^## Direction$/ { f = 1; next } /^## / { f = 0 } f' "$design")"
  printf '%s\n' "$dir" | grep -qE '^Specific to this client: .{40,}' \
    || bad "$design '## Direction' needs a 'Specific to this client: <paragraph>' line"
  sig="$(printf '%s\n' "$dir" | awk '/^Signature elements:/ { f = 1; next } f && /^- ./ { c++; next } f && !/^[[:space:]]*$/ { f = 0 } END { print c + 0 }')"
  [ "$sig" -ge 2 ] || bad "$design '## Direction' needs 'Signature elements:' with at least 2 '- ' items (found $sig)"
  fails="$(grep -n 'FAIL' "$design" | head -n 5)"
  while IFS= read -r l; do
    [ -n "$l" ] && bad "$design:$l (contrast below the threshold for its use)"
  done <<EOF
$fails
EOF
fi

# --- design-tokens.css -----------------------------------------------------
if [ ! -f "$tokens" ]; then
  bad "$tokens missing"
else
  # Blank out /* comments */ but keep their newlines, so line numbers hold.
  hits="$(perl -0pe 's{/\*.*?\*/}{ (my $c = $&) =~ tr/\n//cd; $c }gse' "$tokens" | grep -nE '(https?:)?//|@import')"
  if [ -n "$hits" ]; then
    printf '%s\n' "$hits" | head -n 5 | while IFS= read -r l; do
      echo "pt-design-check: $tokens:$l (no font/CSS host or @import: system or self-hosted only)"
    done
    n=$((n + 1))
  fi
fi

[ "$n" -eq 0 ] || exit 1
echo "pt-design-check: ok"
exit 0
