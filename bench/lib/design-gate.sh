#!/usr/bin/env bash
# Usage: design-gate.sh <task> <design-shots-dir>
# Decides whether a shot set may be given to the design judge. Prints nothing
# when it may; otherwise prints the reasons (one per line) and design_score is
# NA. The set must be complete and clean, the same for every contender:
#   - design-shots.cjs ran and exited 0 (<dir>/exit-code, written by score.sh)
#   - exactly the rubric's shot count for the task (a 9, b 3, c 7), as files
#     shot-NN.png and as manifest entries
#   - every manifest shot ok (2xx page, page found by a link, interaction ok)
# bash 3.2 compatible.
set -u
JQ=/usr/bin/jq
task="${1:-}" dir="${2:-}"
case "$task" in
  a-booking) want=9 ;;
  b-dashboard) want=3 ;;
  c-fix-extend) want=7 ;;
  *) echo "unknown task '$task'"; exit 0 ;;
esac
if [ ! -f "$dir/exit-code" ]; then
  echo "design-shots.cjs did not run"
  exit 0
fi
rc="$(cat "$dir/exit-code")"
[ "$rc" = 0 ] || echo "design-shots.cjs exited $rc"
files="$(ls "$dir" 2>/dev/null | grep -c '^shot-[0-9][0-9]\.png$' | tr -d ' ')"
[ "$files" = "$want" ] || echo "$files shot files, expected $want"
if [ ! -f "$dir/manifest.json" ]; then
  echo "no manifest.json"
  exit 0
fi
entries="$($JQ '.shots | length' "$dir/manifest.json" 2>/dev/null)"
[ "$entries" = "$want" ] || echo "${entries:-no} manifest shots, expected $want"
$JQ -r '.shots[] | select(.ok != true) | "\(.page)@\(.width) (\(.file)): \(.reason // "not ok")"' "$dir/manifest.json" 2>/dev/null
exit 0
