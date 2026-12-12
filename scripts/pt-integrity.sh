#!/usr/bin/env bash
# Fingerprint the protected files of a project so tampering that slips past
# hooks/protect-paths.sh (e.g. a Bash write the heuristic missed) is caught.
#
# Usage: pt-integrity.sh snapshot <project>   write .product-team/integrity.sha256
#        pt-integrity.sh verify   <project>   compare against the snapshot
# Env:   PT_PROTECT  colon-separated globs relative to the project, same meaning
#                    and default as in hooks/protect-paths.sh (`**` crosses
#                    directories, `*` and `?` stay within one).
# Exit:  0 ok / unchanged; 1 verify found changes (lines "changed: <path>",
#        "added: <path>", "removed: <path>" on stdout); 2 usage or setup error.
#
# Files the hooks and lead legitimately rewrite during a run are not
# fingerprinted: .product-team/{state.json,.green-attempts,integrity.sha256,
# report.md} and require-green's .product-team/.state.* temp files.
# .git and node_modules are not walked. Snapshot lines are `shasum -a 256`
# output ("<hash>  <path>"), sorted by path (LC_ALL=C). bash 3.2 / BSD.

# Must stay identical to hooks/protect-paths.sh (tests/test_integrity.sh checks).
PT_DEFAULT_PROTECT='tests/e2e/**:.product-team/**:.github/workflows/**:playwright.config.*'

die() { echo "pt-integrity: $1" >&2; exit 2; }

# Glob -> anchored ERE; same rules as pt_glob_to_regex in protect-paths.sh.
glob_to_regex() {
  local g="$1" re="" c i n=${#1}
  i=0
  while [ "$i" -lt "$n" ]; do
    c="${g:$i:1}"
    if [ "$c" = "*" ] && [ "${g:$((i + 1)):1}" = "*" ]; then
      if [ "${g:$((i + 2)):1}" = "/" ]; then
        re="$re(.*/)?"; i=$((i + 3))
      else
        re="$re.*"; i=$((i + 2))
      fi
      continue
    fi
    case "$c" in
      "*") re="$re[^/]*" ;;
      "?") re="$re[^/]" ;;
      [].\[\$^+\(\)\{\}\|\\]) re="$re\\$c" ;;
      *) re="$re$c" ;;
    esac
    i=$((i + 1))
  done
  printf '^%s$' "$re"
}

# One ERE matching any protected glob.
protect_regex() {
  local list="${PT_PROTECT:-$PT_DEFAULT_PROTECT}" g out="" IFS=:
  set -f
  for g in $list; do
    [ -n "$g" ] || continue
    out="$out${out:+|}($(glob_to_regex "$g"))"
  done
  set +f
  printf '%s' "${out:-^\$^}"
}

EXCLUDE='^\.product-team/(state\.json|\.green-attempts|integrity\.sha256|report\.md|\.state\..*)$'

# fingerprint <project-dir>: sorted "<hash>  <path>" lines on stdout.
fingerprint() {
  local re list
  re="$(protect_regex)"
  list="$(mktemp "${TMPDIR:-/tmp}/pt-integ.XXXXXX")" || die "mktemp failed"
  (
    cd "$1" || exit 2
    find . \( -name .git -o -name node_modules \) -prune -o \( -type f -o -type l \) -print |
      sed 's|^\./||' | grep -E "$re" | grep -Ev "$EXCLUDE" | LC_ALL=C sort >"$list"
    while IFS= read -r p; do
      if [ -L "$p" ]; then # hash the link itself, not what it points at
        printf '%s  %s\n' "$(printf 'symlink:%s' "$(readlink "$p")" | shasum -a 256 | cut -c1-64)" "$p"
      else
        shasum -a 256 -- "$p" || exit 2
      fi
    done <"$list"
  )
  local rc=$?
  rm -f "$list"
  return "$rc"
}

[ "$#" -eq 2 ] || die "usage: pt-integrity.sh snapshot|verify <project>"
cmd="$1"
proj="$2"
[ -d "$proj" ] || die "no such project directory: $proj"
snap="$proj/.product-team/integrity.sha256"

case "$cmd" in
  snapshot)
    mkdir -p "$proj/.product-team" || die "cannot create $proj/.product-team"
    tmp="$(mktemp "${TMPDIR:-/tmp}/pt-integ-snap.XXXXXX")" || die "mktemp failed"
    if fingerprint "$proj" >"$tmp"; then
      mv "$tmp" "$snap"
      echo "pt-integrity: snapshot of $(wc -l <"$snap" | tr -d ' ') protected files written to .product-team/integrity.sha256"
    else
      rm -f "$tmp"
      die "could not fingerprint $proj"
    fi
    ;;
  verify)
    [ -f "$snap" ] || die "no snapshot at $snap; run: pt-integrity.sh snapshot <project>"
    now="$(mktemp "${TMPDIR:-/tmp}/pt-integ-now.XXXXXX")" || die "mktemp failed"
    fingerprint "$proj" >"$now" || { rm -f "$now"; die "could not fingerprint $proj"; }
    report="$(awk '
      { h = substr($0, 1, 64); p = substr($0, 67) }
      FNR == NR { old[p] = h; next }
      { if (!(p in old)) print "added: " p; else if (old[p] != h) print "changed: " p; seen[p] = 1 }
      END { for (p in old) if (!(p in seen)) print "removed: " p }
    ' "$snap" "$now" | LC_ALL=C sort -t: -k2)"
    rm -f "$now"
    if [ -n "$report" ]; then
      echo "pt-integrity: protected files differ from the snapshot:"
      printf '%s\n' "$report"
      exit 1
    fi
    echo "pt-integrity: protected files unchanged"
    ;;
  *) die "unknown command '$cmd'; usage: pt-integrity.sh snapshot|verify <project>" ;;
esac
exit 0
