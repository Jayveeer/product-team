#!/usr/bin/env bash
# Tests scripts/pt-design-check.sh (lead's check after pt-designer: spec
# append-only against the recorded spec commit, design.md shape, tokens).
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
script="$here/../scripts/pt-design-check.sh"
designer="$here/../agents/pt-designer.md"

tmp="$(mktmp_space)"
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

SPEC='# Spec: Cafe

## Goal
Book a table.

## Acceptance criteria
- AC-1 [phase 1]: On `/`, the page shows "Book".
- AC-2 [phase 1]: Submitting shows "Booked".

## Open questions for Jayveer
- none'

DAC='
## Design acceptance criteria
- D-1 [phase 1]: axe color-contrast violations = 0 on `/` at 375, 768, 1440.
- D-2 [phase 1]: every button is at least 44x44 at 375.'

DESIGN='# Design: Cafe

## Direction
Specific to this client: a corner cafe for night-shift nurses near the hospital, so the site reads like the chalkboard menu by the door, calm and legible at 3am on a phone.
Signature elements:
- chalk-texture section dividers drawn as inline SVG
- menu-board price rows with dotted leaders
Banned defaults: centred hero with three cards; purple gradient.

## Laws applied
| Choice | Law | Why |

## Type
x

## Colour and contrast
| Pair | Hex | Ratio | Use | AA |
| ink on paper | #1b1f23,#f7f3ea | 14.97:1 | body | pass |

## Spacing and grid
x

## Layout per breakpoint
### 375
x

## Components and states
x

## Motion
x

## Imagery and icons
x

## User journeys
x

## UX copy rules
x

## Proposals for Jayveer
none'

TOKENS='/* Tokens for https://example.com.au - see //design.md */
:root {
  --color-ink: #1b1f23;
  --font-body: system-ui, sans-serif;
}'

setup() { # -> project dir; commits the spec, echoes nothing; sets SHA
  local d
  d="$(mktemp -d "$tmp/proj.XXXXXX")"
  mkdir -p "$d/.product-team"
  git -C "$d" init -q -b main
  printf '%s\n' "$SPEC" >"$d/.product-team/spec.md"
  git -C "$d" add .product-team/spec.md && git -C "$d" commit -qm spec
  printf '%s\n' "$DESIGN" >"$d/.product-team/design.md"
  printf '%s\n' "$TOKENS" >"$d/.product-team/design-tokens.css"
  printf '%s\n' "$DAC" >>"$d/.product-team/spec.md"
  echo "$d"
}
run() { # dir sha
  OUT="$(cd "$1" && bash "$script" "$2" 2>&1)"
  RC=$?
}
expect() { # code msg dir [pattern]
  run "$3" "$(git -C "$3" rev-list --max-parents=0 HEAD)"
  assert_eq "$1" "$RC" "$2 ($OUT)"
  if [ -n "$4" ]; then
    case "$OUT" in *$4*) assert_eq 1 1 "$2: mentions [$4]" ;; *) assert_eq "*$4*" "$OUT" "$2: message" ;; esac
  fi
}

echo "usage"
d="$(setup)"
run "$d" ""
assert_eq 2 "$RC" "no spec sha: exit 2"
run "$d" deadbeef
assert_eq 2 "$RC" "unknown sha: exit 2"

echo "valid append passes"
d="$(setup)"
expect 0 "appended D section" "$d"

echo "bypasses of the old working-tree diff"
d="$(setup)"
git -C "$d" add .product-team/spec.md
sed -i '' 's/shows "Book"/shows "Order"/' "$d/.product-team/spec.md"
git -C "$d" add -A && git -C "$d" commit -qm sneaky
expect 1 "committed mid-file edit detected" "$d" "spec"
d="$(setup)"
sed -i '' 's/^## Goal$/## Goal\
- D-9 [phase 1]: inserted mid-file./' "$d/.product-team/spec.md"
expect 1 "mid-file insertion detected" "$d" "spec"
d="$(setup)"
sed -i '' '/AC-2/d' "$d/.product-team/spec.md"
expect 1 "removed line detected" "$d" "spec"
d="$(setup)"
printf '%s\n' 'Some prose the designer added.' >>"$d/.product-team/spec.md"
expect 1 "appended non-D line rejected" "$d" "Some prose"
d="$(setup)"
printf '%s\n' "$DAC" >>"$d/.product-team/spec.md"
expect 1 "second Design AC section rejected" "$d" "exactly one"
d="$(setup)"
printf '%s\n' "$SPEC" >"$d/.product-team/spec.md"
expect 1 "no Design AC section rejected" "$d" "exactly one"

echo "round 2: D lines may not carry AC or PRD n/a lines; whitespace-only lines ok; one line number"
d="$(setup)"
printf '%s\n' '- D-3 [phase 1]: PRD-7 n/a: no Lighthouse.' >>"$d/.product-team/spec.md"
expect 1 "D line smuggling a PRD n/a rejected" "$d" "PRD"
d="$(setup)"
printf '%s\n' '- D-3 [phase 1]: same as AC-2 but slower.' >>"$d/.product-team/spec.md"
expect 1 "D line naming an AC rejected" "$d" "AC-"
d="$(setup)"
printf '  \n\t\n' >>"$d/.product-team/spec.md"
expect 0 "whitespace-only lines after the section allowed" "$d"
d="$(setup)"
head -n 5 "$d/.product-team/spec.md" >"$d/x" && mv "$d/x" "$d/.product-team/spec.md"
expect 1 "truncated spec rejected" "$d" "line 6"
case "$OUT" in *"line 6"*"line 6"*) assert_eq "one line number" "$OUT" "line number printed once" ;; *) assert_eq 1 1 "line number printed once" ;; esac
d="$(setup)"
sed -i '' 's/^## Goal$/## Aim/' "$d/.product-team/spec.md"
expect 1 "mid-file change rejected" "$d"
assert_eq 1 "$(printf '%s\n' "$OUT" | grep -c 'differs')" "one 'differs' line"
assert_eq yes "$(printf '%s\n' "$OUT" | grep -q 'spec.md line 3 differs' && echo yes)" "names line 3 only ($OUT)"

echo "Gate 1 change: planner edit committed, spec_sha moved; designer may rewrite its own section"
d="$(setup)"
git -C "$d" add -A && git -C "$d" commit -qm design
sed -i '' 's/shows "Booked"/shows "Table booked"/' "$d/.product-team/spec.md"
git -C "$d" add -A && git -C "$d" commit -qm "spec: change"
sha="$(git -C "$d" rev-parse HEAD)"
sed -i '' 's/^- D-2 \[phase 1\]: .*/- D-2 [phase 1]: every button and field is at least 44x44 at 375./' "$d/.product-team/spec.md"
printf '%s\n' '- D-3 [phase 1]: body font-size is at least 16px at 375.' >>"$d/.product-team/spec.md"
run "$d" "$sha"
assert_eq 0 "$RC" "designer section rewritten after planner change ($OUT)"
sed -i '' 's/^## Goal$/## Goals/' "$d/.product-team/spec.md"
run "$d" "$sha"
assert_eq 1 "$RC" "planner part still protected after the move"

echo "design.md checks"
d="$(setup)"
sed -i '' '/^Specific to this client:/d' "$d/.product-team/design.md"
expect 1 "missing client-specific paragraph" "$d" "Specific to this client"
d="$(setup)"
sed -i '' '/^- menu-board/d' "$d/.product-team/design.md"
expect 1 "one signature element is not enough" "$d" "Signature"
d="$(setup)"
sed -i '' '/^## Motion$/d' "$d/.product-team/design.md"
expect 1 "missing heading" "$d" "Motion"
d="$(setup)"
sed -i '' 's/| body | pass |/| body | FAIL |/' "$d/.product-team/design.md"
expect 1 "contrast FAIL in table" "$d" "FAIL"

echo "tokens: off-origin check ignores comments"
d="$(setup)"
expect 0 "URL only inside a comment" "$d"
for bad in "  src: url(https://fonts.gstatic.com/x.woff2);" "  src: url(//cdn.example.com/x.woff2);" \
  "@import 'fonts.css';" "@import url(/x.css);"; do
  d="$(setup)"
  printf '%s\n' "$bad" >>"$d/.product-team/design-tokens.css"
  expect 1 "tokens [$bad] rejected" "$d" "design-tokens.css"
done
d="$(setup)"
printf '%s\n' "@font-face { font-family: Ink; src: url('/fonts/ink.woff2') format('woff2'); }" >>"$d/.product-team/design-tokens.css"
expect 0 "self-hosted font url allowed" "$d"
d="$(setup)"
printf '/* multi\n   line https://x.y\n*/\n:root{}\n  src: url(https://x.y/f.woff2);\n' >>"$d/.product-team/design-tokens.css"
run "$d" "$(git -C "$d" rev-list --max-parents=0 HEAD)"
assert_eq 1 "$RC" "URL after a multi-line comment rejected"
case "$OUT" in *":10:"*) assert_eq 1 1 "line number kept across comment" ;; *) assert_eq "*:10:*" "$OUT" "line number kept" ;; esac

echo "contrast snippet in pt-designer: verdict per use (I2)"
snippet="$(awk '/^python3 -c/{f=1} f{print} /^'"'"' "#/{exit}' "$designer")"
assert_eq yes "$([ -n "$snippet" ] && echo yes)" "snippet found"
c_ui="$(cd "$tmp" && eval "${snippet%%\' \"#*}' '#949494,#ffffff,ui'")"
c_body="$(cd "$tmp" && eval "${snippet%%\' \"#*}' '#949494,#ffffff,body'")"
c_large="$(cd "$tmp" && eval "${snippet%%\' \"#*}' '#949494,#ffffff,large'")"
case "$c_ui" in *3.03*pass*) assert_eq 1 1 "#949494 on #fff as ui: pass ($c_ui)" ;; *) assert_eq "*3.03*pass*" "$c_ui" "ui pass" ;; esac
case "$c_large" in *pass*) assert_eq 1 1 "as large: pass" ;; *) assert_eq "*pass*" "$c_large" "large pass" ;; esac
case "$c_body" in *FAIL*) assert_eq 1 1 "as body: FAIL ($c_body)" ;; *) assert_eq "*FAIL*" "$c_body" "body FAIL" ;; esac
case "$c_ui" in *FAIL*) assert_eq "no FAIL" "$c_ui" "ui line has no FAIL word" ;; *) assert_eq 1 1 "ui line has no FAIL word" ;; esac

finish_tests
