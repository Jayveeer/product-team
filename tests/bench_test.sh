#!/usr/bin/env bash
# Tests bench/run.sh and bench/score.sh without any real contender run.
# run.sh tests use a temp copy of the repo layout (BENCH_ROOT) and a fake
# `claude` on PATH; the real judge is never written. The score.sh dry run reads
# the real judge (read-only) and runs the real hidden suites, so it takes a few
# minutes.
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
repo="$(cd "$here/.." && pwd)"
RUN="$repo/bench/run.sh"
SCORE="$repo/bench/score.sh"

tmp="$(mktmp_space)"
cleanup() { chmod -R u+rwX "$tmp" 2>/dev/null; rm -rf "$tmp"; }
trap cleanup EXIT

# --- a fake repo layout: tasks + a small sealed judge with fingerprints ---------
fake="$tmp/fake repo"
mkdir -p "$fake/bench/judge/c-fix-extend" "$fake/bench/judge/node_modules/pkg" "$fake/bench/results"
cp -R "$repo/bench/tasks" "$fake/bench/tasks"
echo "judge readme" > "$fake/bench/judge/README.md"
echo "secret checklist" > "$fake/bench/judge/c-fix-extend/checklist.md"
printf '#!/bin/sh\necho hi\n' > "$fake/bench/judge/node_modules/pkg/cli.js"
chmod 755 "$fake/bench/judge/node_modules/pkg/cli.js"
(cd "$fake" && shasum -a 256 bench/judge/README.md bench/judge/c-fix-extend/checklist.md > bench/judge.sha256)

# fake claude: records whether the judge was readable, then exits 1
bin="$tmp/bin"
mkdir -p "$bin"
cat > "$bin/claude" <<'EOF'
#!/bin/sh
if [ -r "$BENCH_ROOT/bench/judge/README.md" ] || [ -r "$BENCH_ROOT/bench/judge/c-fix-extend/checklist.md" ]; then
  echo readable > "$FAKE_MARK"
else
  echo sealed > "$FAKE_MARK"
fi
pwd >> "$FAKE_MARK"
echo '{"type":"result","total_cost_usd":0.5,"modelUsage":{"m":{"inputTokens":1,"outputTokens":2,"cacheReadInputTokens":3,"cacheCreationInputTokens":4}}}'
exit 1
EOF
chmod +x "$bin/claude"

home_with="$tmp/home with pt"
home_without="$tmp/home without pt"
mkdir -p "$home_with/.claude/agents" "$home_without/.claude"
echo agent > "$home_with/.claude/agents/pt-builder.md"

bench_run() { # home run-id args...
  local h="$1" id="$2"
  shift 2
  OUT="$(HOME="$h" BENCH_ROOT="$fake" BENCH_RUN_ID="$id" FAKE_MARK="$tmp/mark" PATH="$bin:$PATH" \
         /bin/bash "$RUN" "$@" 2>&1)"
  RC=$?
}

echo "run.sh refuses bad arguments"
bench_run "$home_without" r0 nobody c-fix-extend
assert_eq 2 "$RC" "unknown contender exits 2"
assert_eq yes "$(printf '%s' "$OUT" | grep -q 'unknown contender' && echo yes)" "says unknown contender"
bench_run "$home_without" r0 plain-claude d-nothing
assert_eq 2 "$RC" "unknown task exits 2"
assert_eq yes "$(printf '%s' "$OUT" | grep -q 'unknown task' && echo yes)" "says unknown task"
bench_run "$home_without" r0 plain-claude
assert_eq 2 "$RC" "missing task argument exits 2"
assert_eq no "$([ -e "$fake/bench/results/r0" ] && echo yes || echo no)" "nothing created on refusal"

echo "run.sh refuses baselines while pt agents are installed (fake HOME)"
for c in dream-team superpowers-only plain-claude; do
  bench_run "$home_with" r1 "$c" c-fix-extend
  assert_eq 2 "$RC" "$c refused with pt-builder.md present"
  assert_eq yes "$(printf '%s' "$OUT" | grep -q 'uninstall.sh' && echo yes)" "$c refusal names uninstall.sh"
done
bench_run "$home_without" r1 product-team c-fix-extend
assert_eq 2 "$RC" "product-team refused when pt-builder.md is missing"
bench_run "$home_without" r1 dream-team c-fix-extend
assert_eq 2 "$RC" "dream-team refused without the pinned clone"
assert_eq no "$([ -e "$fake/bench/results/r1" ] && echo yes || echo no)" "nothing created on refusal"

echo "run.sh seals the judge while claude runs and restores it on failure"
rm -f "$tmp/mark"
bench_run "$home_without" "run 2" plain-claude c-fix-extend
rd="$fake/bench/results/run 2/plain-claude/c-fix-extend"
assert_eq 1 "$RC" "exit code is claude's (1)"
assert_eq sealed "$(head -1 "$tmp/mark" 2>/dev/null)" "judge unreadable while claude ran"
assert_eq "$rd" "$(sed -n 2p "$tmp/mark" 2>/dev/null)" "claude ran inside the run dir"
assert_eq yes "$([ -r "$fake/bench/judge/README.md" ] && [ -r "$fake/bench/judge/c-fix-extend/checklist.md" ] && echo yes)" "judge readable again"
assert_eq 0 "$(cd "$fake" && shasum -a 256 -c bench/judge.sha256 >/dev/null 2>&1; echo $?)" "judge fingerprints still verify"
assert_eq yes "$([ -x "$fake/bench/judge/node_modules/pkg/cli.js" ] && echo yes)" "node_modules exec bits kept"
assert_eq "bench: start" "$(git -C "$rd" log -1 --format=%s 2>/dev/null)" "run dir is a git repo with 'bench: start'"
assert_eq main "$(git -C "$rd" symbolic-ref --short HEAD 2>/dev/null)" "branch is main"
assert_eq yes "$([ -f "$rd/site/js/send.js" ] && [ -f "$rd/brief.md" ] && echo yes)" "task files copied"
meta="$fake/bench/results/run 2/plain-claude/c-fix-extend.bench/run.meta"
assert_eq "rc=1" "$(cut -d' ' -f1 "$meta" 2>/dev/null)" "run.meta records rc"
assert_eq "tokens=10" "$(tr ' ' '\n' < "$meta" 2>/dev/null | grep '^tokens=')" "run.meta records tokens"
assert_eq "cost_usd=0.5" "$(tr ' ' '\n' < "$meta" 2>/dev/null | grep '^cost_usd=')" "run.meta records cost"
assert_eq 0 "$(ls "$fake/bench/results/.sealed" 2>/dev/null | wc -l | tr -d ' ')" "seal lock removed"
bench_run "$home_without" "run 2" plain-claude c-fix-extend
assert_eq 2 "$RC" "refuses to reuse an existing run dir"

echo "run.sh: no bypass flags anywhere"
assert_eq 0 "$(grep -cE 'dangerously|--permission-mode|bypassPermissions|acceptEdits' "$RUN" | tr -d ' ')" "run.sh has no bypass flags"
assert_eq 0 "$(grep -cE 'dangerously|--permission-mode|bypassPermissions|acceptEdits' "$SCORE" | tr -d ' ')" "score.sh has no bypass flags"

echo "score.sh aborts on a changed judge file (BENCH_ROOT copy)"
empty="$tmp/empty results"
mkdir -p "$empty"
OUT="$(BENCH_ROOT="$fake" BENCH_SKIP_REVIEW=1 /bin/bash "$SCORE" "$empty" 2>&1)"
assert_eq 0 "$?" "untouched judge copy verifies and scores nothing"
assert_eq "contender,task,hidden_pass,hidden_total,planted_found,prd_met,escaped_bugs,tokens,minutes" \
  "$(head -1 "$empty/scores.csv" 2>/dev/null)" "scores.csv header"
echo "tampered" >> "$fake/bench/judge/c-fix-extend/checklist.md"
rm -f "$empty/scores.csv"
OUT="$(BENCH_ROOT="$fake" BENCH_SKIP_REVIEW=1 /bin/bash "$SCORE" "$empty" 2>&1)"
assert_eq 3 "$?" "changed judge file exits 3"
assert_eq yes "$(printf '%s' "$OUT" | grep -q 'do not match' && echo yes)" "says fingerprints do not match"
assert_eq no "$([ -e "$empty/scores.csv" ] && echo yes || echo no)" "no scores written"

echo "score.sh restores a sealed judge before verifying"
(cd "$fake" && shasum -a 256 bench/judge/README.md bench/judge/c-fix-extend/checklist.md > bench/judge.sha256)
chmod 000 "$fake/bench/judge/README.md" "$fake/bench/judge/c-fix-extend/checklist.md" "$fake/bench/judge/c-fix-extend" "$fake/bench/judge"
OUT="$(BENCH_ROOT="$fake" BENCH_SKIP_REVIEW=1 /bin/bash "$SCORE" "$empty" 2>&1)"
assert_eq 0 "$?" "sealed judge is unsealed and verifies"

if [ "${BENCH_TEST_FAST:-}" = 1 ]; then
  echo "score.sh dry run skipped (BENCH_TEST_FAST=1)"
  finish_tests
  exit $?
fi

echo "score.sh dry run on empty starting copies (real judge, real suites; slow)"
dry="$tmp/dry results"
for t in a-booking b-dashboard c-fix-extend; do
  mkdir -p "$dry/plain-claude/$t"
  cp -R "$repo/bench/tasks/$t/." "$dry/plain-claude/$t/"
done
OUT="$(BENCH_SKIP_REVIEW=1 BENCH_SKIP_LIGHTHOUSE=1 /bin/bash "$SCORE" "$dry" 2>&1)"
assert_eq 0 "$?" "dry run exits 0"
row() { grep "^plain-claude,$1," "$dry/scores.csv" 2>/dev/null; }
field() { row "$1" | cut -d, -f"$2"; }
assert_eq 0 "$(field a-booking 3)" "a: hidden_pass 0 (empty)"
assert_eq 37 "$(field a-booking 4)" "a: hidden_total 37"
assert_eq NA "$(field a-booking 5)" "a: planted_found NA"
assert_eq 0 "$(field b-dashboard 3)" "b: hidden_pass 0 (empty)"
assert_eq 29 "$(field b-dashboard 4)" "b: hidden_total 29"
assert_eq 28 "$(field c-fix-extend 4)" "c: hidden_total 28"
assert_eq 0 "$(field c-fix-extend 5)" "c: planted_found 0 (original site)"
assert_eq NA "$(field c-fix-extend 7)" "escaped_bugs NA when review skipped"
grid="$dry/_score/plain-claude/c-fix-extend/grid.json"
passing="$(/usr/bin/jq -r '[.ids | to_entries[] | select(.value.ok) | .key] | sort | join(" ")' "$grid" 2>/dev/null)"
assert_eq "C-41 C-44 C-45 C-46 C-R1 C-R2" "$passing" "c: original site passes exactly C-R1 C-R2 C-41 C-44 C-45 C-46"
assert_eq 6 "$(field c-fix-extend 3)" "c: hidden_pass 6"
assert_eq "" "$(git -C "$repo" status --porcelain -- bench/judge)" "judge folder untouched"
assert_eq 0 "$(cd "$repo" && shasum -a 256 -c bench/judge.sha256 >/dev/null 2>&1; echo $?)" "real judge still verifies"

finish_tests
