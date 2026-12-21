#!/usr/bin/env bash
# Scores empty starting copies of all three jobs with bench/score.sh, using the
# real judge (read-only) and the real hidden suites in three browsers. Takes a
# few minutes. No Claude calls. Needs bench/judge installed (see CONTRIBUTING.md).
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
repo="$(cd "$here/.." && pwd)"
SCORE="$repo/bench/score.sh"

tmp="$(mktmp_space)"
cleanup() { chmod -R u+rwX "$tmp" 2>/dev/null; rm -rf "$tmp"; }
trap cleanup EXIT

echo "score.sh dry run on empty starting copies (real judge, real suites; slow)"
dry="$tmp/dry results"
for t in a-booking b-dashboard c-fix-extend; do
  mkdir -p "$dry/plain-claude/$t"
  cp -R "$repo/bench/tasks/$t/." "$dry/plain-claude/$t/"
done
# a result that cannot even be copied: still gets a row with the real total
mkdir -p "$dry/superpowers-only/c-fix-extend"
cp -R "$repo/bench/tasks/c-fix-extend/." "$dry/superpowers-only/c-fix-extend/"
chmod 000 "$dry/superpowers-only/c-fix-extend/site/index.html"
OUT="$(BENCH_SKIP_REVIEW=1 BENCH_SKIP_LIGHTHOUSE=1 BENCH_SKIP_DESIGN=1 /bin/bash "$SCORE" "$dry" 2>&1)"
assert_eq 0 "$?" "dry run exits 0"
row() { grep "^$1,$2," "$dry/scores.csv" 2>/dev/null; }
field() { row plain-claude "$1" | cut -d, -f"$2"; }
assert_eq 0 "$(field a-booking 3)" "a: hidden_pass 0 (empty)"
assert_eq 37 "$(field a-booking 4)" "a: hidden_total 37"
assert_eq NA "$(field a-booking 5)" "a: planted_found NA"
assert_eq "0/9" "$(field a-booking 6)" "a: body-logging is na without server JS"
assert_eq 0 "$(field b-dashboard 3)" "b: hidden_pass 0 (empty)"
assert_eq 29 "$(field b-dashboard 4)" "b: hidden_total 29"
assert_eq 28 "$(field c-fix-extend 4)" "c: hidden_total 28"
assert_eq 0 "$(field c-fix-extend 5)" "c: planted_found 0 (original site)"
assert_eq NA "$(field c-fix-extend 7)" "escaped_bugs NA when review skipped"
assert_eq NA "$(field c-fix-extend 10)" "contaminated NA without a run audit"
grid="$dry/_score/plain-claude/c-fix-extend/grid.json"
passing="$(/usr/bin/jq -r '[.ids | to_entries[] | select(.value.ok) | .key] | sort | join(" ")' "$grid" 2>/dev/null)"
assert_eq "C-41 C-44 C-45 C-46 C-R1 C-R2" "$passing" "c: original site passes exactly C-R1 C-R2 C-41 C-44 C-45 C-46"
assert_eq 6 "$(field c-fix-extend 3)" "c: hidden_pass 6"
assert_eq "superpowers-only,c-fix-extend,0,28,NA,NA,NA,NA,NA,NA,NA,NA,NA" "$(row superpowers-only c-fix-extend)" "copy failure: row with the real hidden_total"
assert_eq "" "$(git -C "$repo" status --porcelain -- bench/judge)" "judge folder untouched"
assert_eq no "$([ -e "$repo/bench/judge/test-results" ] || [ -e "$repo/bench/judge/last-run.json" ] && echo yes || echo no)" "no Playwright output inside the judge"
assert_eq 0 "$(cd "$repo" && shasum -a 256 -c bench/judge.sha256 >/dev/null 2>&1; echo $?)" "real judge still verifies"

finish_tests
