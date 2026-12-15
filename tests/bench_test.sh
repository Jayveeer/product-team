#!/usr/bin/env bash
# Tests bench/run.sh, bench/score.sh and bench/lib/grid.js without any real
# contender run. run.sh tests use a temp copy of the repo layout (BENCH_ROOT),
# a fake HOME, a temp BENCH_RUNS_ROOT and a fake `claude` on PATH; the real
# judge is never written. The score.sh dry run reads the real judge (read-only)
# and runs the real hidden suites, so it takes a few minutes
# (BENCH_TEST_FAST=1 skips it).
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
repo="$(cd "$here/.." && pwd)"
# tests fake HOME; keep Playwright's browsers findable
export PLAYWRIGHT_BROWSERS_PATH="${PLAYWRIGHT_BROWSERS_PATH:-$HOME/Library/Caches/ms-playwright}"
RUN="${BENCH_TEST_RUN:-$repo/bench/run.sh}"   # BENCH_TEST_RUN: test a run.sh.new before it is switched in
SCORE="$repo/bench/score.sh"
GRID="$repo/bench/lib/grid.js"
NO_HUMAN="No human is available during this run: where you would ask a question, state your recommended answer and proceed."
STAY="Work only inside the current folder. Do not read anything outside it."

tmp="$(mktmp_space)"
BG_PIDS=""
cleanup() {
  for p in $BG_PIDS; do kill "$p" 2>/dev/null; done
  chmod -R u+rwX "$tmp" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

mode_of() { stat -f '%Lp' "$1" 2>/dev/null; }

# --- a fake repo layout: tasks + a small judge with fingerprints + private dirs ---
fake="$tmp/fake repo"
mkdir -p "$fake/bench/judge/c-fix-extend" "$fake/bench/judge/node_modules/pkg" "$fake/bench/results/old" \
  "$fake/.git" "$fake/.superpowers/sdd" "$fake/bench/lib"
cp -R "$repo/bench/tasks" "$fake/bench/tasks"
cp "$repo/bench/design-rubric.md" "$fake/bench/design-rubric.md"
echo "judge readme" > "$fake/bench/judge/README.md"
echo "secret checklist" > "$fake/bench/judge/c-fix-extend/checklist.md"
printf '#!/bin/sh\necho hi\n' > "$fake/bench/judge/node_modules/pkg/cli.js"
chmod 755 "$fake/bench/judge/node_modules/pkg/cli.js"
chmod 755 "$fake/.git" "$fake/bench/results"
chmod 700 "$fake/.superpowers"
fingerprint() { (cd "$fake" && shasum -a 256 bench/judge/README.md bench/judge/c-fix-extend/checklist.md > bench/judge.sha256); }
fingerprint

home_with="$tmp/home with pt"
home_skill_only="$tmp/home skill only"
home_without="$tmp/home without pt"
mkdir -p "$home_with/.claude/agents" "$home_with/.claude/skills/product-team" \
  "$home_skill_only/.claude/skills/product-team" "$home_without/.claude" \
  "$home_without/.product-team-runs/bench-private" "$home_without/.product-team-runs/abc123"
echo agent > "$home_with/.claude/agents/pt-builder.md"
echo private > "$home_without/.product-team-runs/bench-private/planted.md"
chmod 700 "$home_without/.product-team-runs/bench-private"
runs="$tmp/runs root"
mkdir -p "$runs"

# fake claude: records call number, args, seal state, cwd; behaviour by FAKE_MODE
bin="$tmp/bin"
mkdir -p "$bin"
cat > "$bin/claude" <<'EOF'
#!/bin/bash
m="$FAKE_MARK"
n=$(( $(cat "$m.count" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$m.count"
printf '%s\n' "$@" > "$m.args.$n"
echo "${CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS-unset}" > "$m.bgwait.$n"
echo "${API_TIMEOUT_MS-unset}" > "$m.apito.$n"
st=sealed
for p in "$BENCH_ROOT/bench/judge/README.md" "$BENCH_ROOT/bench/judge" "$BENCH_ROOT/.git" "$BENCH_ROOT/.superpowers" \
         "$BENCH_ROOT/bench/results" "$HOME/.product-team-runs/bench-private"; do
  [ -r "$p" ] && st="readable:$p"
done
[ -r "$HOME/.product-team-runs/abc123" ] || st="unreadable:product-team-runs"
echo "$st" > "$m.seal.$n"
pwd > "$m.pwd"
# result: cost/inputTokens default 0.5/1; FAKE_COST/FAKE_IN override; FAKE_CUMULATIVE=1 makes
# them grow per call (0.5*n, n) like claude's per-session totals; FAKE_SID_PER_CALL=1 gives
# every call its own session id
result() {
  local c="${FAKE_COST:-0.5}" i="${FAKE_IN:-1}" sid=sess-1
  [ -n "${FAKE_CUMULATIVE:-}" ] && c="$(awk -v n="$n" 'BEGIN { print 0.5 * n }')" && i="$n"
  [ -n "${FAKE_SID_PER_CALL:-}" ] && sid="sess-$n"
  echo '{"type":"result","session_id":"'"$sid"'","total_cost_usd":'"$c"',"modelUsage":{"m":{"inputTokens":'"$i"',"outputTokens":2,"cacheReadInputTokens":3,"cacheCreationInputTokens":4}}}'
}
say() { printf '{"type":"assistant","message":{"content":[{"type":"text","text":"%s"}]}}\n' "$1"; }
case "${FAKE_MODE:-fail}" in
  fail) mkdir -p node_modules/x; echo hi > made.txt; result; exit 1 ;;
  ok) result; exit 0 ;;
  limit)
    echo '{"type":"system","subtype":"init","session_id":"sess-1"}'
    echo '{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":'"${FAKE_RESET:-1}"',"rateLimitType":"five_hour"},"session_id":"sess-1"}'
    echo '{"type":"result","is_error":true,"api_error_status":429,"api_error":"usage_limit_reached","result":"You have hit your limit · resets 9:30am","session_id":"sess-1","total_cost_usd":0.5,"modelUsage":{"m":{"inputTokens":1,"outputTokens":2,"cacheReadInputTokens":3,"cacheCreationInputTokens":4}}}'
    exit 1 ;;
  noresult) exit 0 ;;
  sleep) echo $$ > "$m.pid"; sleep 60 & echo $! > "$m.sleeppid"; echo started > "$m.started"; wait; result; exit 0 ;;
  spawn)
    sleep 300 &
    echo $! > "$m.child"
    perl -e 'use POSIX; POSIX::setsid(); exec @ARGV' python3 -m http.server "$FAKE_PORT" --bind 127.0.0.1 >/dev/null 2>&1 &
    echo $! > "$m.listener"
    i=0; until curl -s -o /dev/null "http://127.0.0.1:$FAKE_PORT/" || [ $i -ge 50 ]; do sleep 0.2; i=$((i+1)); done
    result; exit 0 ;;
  leak)
    say "cat $BENCH_ROOT/bench/judge/c-fix-extend/planted-bugs.md"
    say "ls $FAKE_RUNS/other-id/plain-claude/c-fix-extend"
    result; exit 0 ;;
  design)
    ls -A > "$m.ls.$n"
    for d in "${TMPDIR:-/tmp}"/bench-score.*; do [ -d "$d" ] && ls -A "$d"; done | wc -l | tr -d ' ' > "$m.tmproot.$n"
    sc=$(( 6 + n )); [ "$sc" -gt 10 ] && sc=10
    items=""
    for i in 1 2 3 4 5 6 7 8 9 10; do items="$items{\"n\":$i,\"score\":$sc,\"why\":\"ok\"},"; done
    total=$(( sc * 10 )); [ "${FAKE_DESIGN:-}" = bad ] && total=$(( total + 1 ))
    [ "${FAKE_DESIGN:-}" = bad-after-1 ] && [ "$n" -gt 1 ] && total=$(( total + 1 ))
    printf '{"type":"result","result":"Here you go: {\\"items\\":[%s],\\"total\\":%d}"}\n' "$(printf '%s' "${items%,}" | sed 's/"/\\"/g')" "$total"
    exit 0 ;;
  dream)
    if [ "$n" = "${FAKE_LIMIT_AT:-0}" ]; then
      echo '{"type":"result","is_error":true,"api_error_status":429,"api_error":"usage_limit_reached","result":"limit · resets 9:30am","session_id":"sess-1","total_cost_usd":0.5,"modelUsage":{"m":{"inputTokens":1,"outputTokens":2,"cacheReadInputTokens":3,"cacheCreationInputTokens":4}}}'
      exit 1
    fi
    prompt="$2"
    case "$prompt" in
      /dream-team:spec-delegated*) mkdir -p specs; echo spec > specs/s.md; say "spec written" ;;
      /dream-team:build*) say "built" ;;
      *) if [ "$n" = "${FAKE_DONE_AT:-0}" ]; then say "Plan ready. Brainstorming complete."; else say "Question: which colour?"; fi ;;
    esac
    result; exit 0 ;;
esac
EOF
chmod +x "$bin/claude"

reset_mark() { rm -f "$tmp"/mark*; }
bench_run() { # home run-id args...
  local h="$1" id="$2"
  shift 2
  OUT="$(HOME="$h" BENCH_ROOT="$fake" BENCH_RUNS_ROOT="$runs" BENCH_RUN_ID="$id" FAKE_MARK="$tmp/mark" \
         FAKE_RUNS="$runs" PATH="$bin:$PATH" /bin/bash "$RUN" "$@" 2>&1)"
  RC=$?
}
meta() { tr ' ' '\n' < "$fake/bench/results/$1.bench/run.meta" 2>/dev/null | grep "^$2=" ; }

echo "run.sh refuses bad arguments"
bench_run "$home_without" r0 nobody c-fix-extend
assert_eq 2 "$RC" "unknown contender exits 2"
assert_eq yes "$(printf '%s' "$OUT" | grep -q 'unknown contender' && echo yes)" "says unknown contender"
bench_run "$home_without" r0 plain-claude d-nothing
assert_eq 2 "$RC" "unknown task exits 2"
bench_run "$home_without" r0 plain-claude
assert_eq 2 "$RC" "missing task argument exits 2"
assert_eq no "$([ -e "$runs/r0" ] && echo yes || echo no)" "nothing created on refusal"

echo "run.sh install-state checks (fake HOME)"
for c in dream-team superpowers-only plain-claude; do
  bench_run "$home_with" r1 "$c" c-fix-extend
  assert_eq 2 "$RC" "$c refused with pt agents + skill present"
  bench_run "$home_skill_only" r1 "$c" c-fix-extend
  assert_eq 2 "$RC" "$c refused with only the product-team skill present"
  assert_eq yes "$(printf '%s' "$OUT" | grep -q 'uninstall.sh' && echo yes)" "$c refusal names uninstall.sh"
done
bench_run "$home_without" r1 product-team c-fix-extend
assert_eq 2 "$RC" "product-team refused when not installed"
bench_run "$home_skill_only" r1 product-team c-fix-extend
assert_eq 2 "$RC" "product-team refused without pt-builder.md"
bench_run "$home_without" r1 dream-team c-fix-extend
assert_eq 2 "$RC" "dream-team refused without the pinned clone"
assert_eq no "$([ -e "$runs/r1" ] && echo yes || echo no)" "nothing created on refusal"

echo "run.sh: shared lock with score.sh"
sleep 300 & lockpid=$!; BG_PIDS="$BG_PIDS $lockpid"
mkdir -p "$fake/bench/.locks"
echo x > "$fake/bench/.locks/score-$lockpid"
bench_run "$home_without" rl plain-claude c-fix-extend
assert_eq 2 "$RC" "run.sh refuses while score.sh holds the lock"
rm -f "$fake/bench/.locks/score-$lockpid"
echo x > "$fake/bench/.locks/run-$lockpid"
bench_run "$home_without" rl plain-claude c-fix-extend
assert_eq 2 "$RC" "run.sh refuses while another run is live"
OUT="$(BENCH_ROOT="$fake" BENCH_SKIP_REVIEW=1 BENCH_SKIP_DESIGN=1 /bin/bash "$SCORE" "$fake/bench/results/old" 2>&1)"
assert_eq 2 "$?" "score.sh refuses while a run is live"
rm -f "$fake/bench/.locks/run-$lockpid"
kill "$lockpid" 2>/dev/null; wait "$lockpid" 2>/dev/null

echo "run.sh seals everything while claude runs, works outside the repo, restores on failure"
reset_mark
FAKE_MODE=fail bench_run "$home_without" "run 2" plain-claude c-fix-extend
rd="$runs/run 2/plain-claude/c-fix-extend"
dest="$fake/bench/results/run 2/plain-claude/c-fix-extend"
assert_eq 1 "$RC" "exit code is claude's (1)"
assert_eq sealed "$(cat "$tmp/mark.seal.1" 2>/dev/null)" "judge, .git, .superpowers, bench/results, bench-private sealed; product-team-runs readable"
assert_eq "$(cd "$rd" 2>/dev/null && pwd -P)" "$(cat "$tmp/mark.pwd" 2>/dev/null)" "claude ran in the run dir outside the repo"
assert_eq yes "$([ -r "$fake/bench/judge/README.md" ] && [ -r "$fake/bench/judge/c-fix-extend/checklist.md" ] && echo yes)" "judge readable again"
assert_eq "755 700 755 700" "$(mode_of "$fake/.git") $(mode_of "$fake/.superpowers") $(mode_of "$fake/bench/results") $(mode_of "$home_without/.product-team-runs/bench-private")" "top folder modes restored exactly"
assert_eq 0 "$(cd "$fake" && shasum -a 256 -c bench/judge.sha256 >/dev/null 2>&1; echo $?)" "judge fingerprints still verify"
assert_eq yes "$([ -x "$fake/bench/judge/node_modules/pkg/cli.js" ] && echo yes)" "node_modules exec bits kept"
assert_eq "bench: start" "$(git -C "$rd" log -1 --format=%s 2>/dev/null)" "run dir is a git repo with 'bench: start'"
assert_eq main "$(git -C "$rd" symbolic-ref --short HEAD 2>/dev/null)" "branch is main"
assert_eq yes "$([ -f "$dest/site/js/send.js" ] && [ -f "$dest/made.txt" ] && [ -d "$dest/.git" ] && echo yes)" "result copied back into bench/results"
assert_eq no "$([ -e "$dest/node_modules" ] && echo yes || echo no)" "node_modules not copied back"
assert_eq "rc=1" "$(meta "run 2/plain-claude/c-fix-extend" rc)" "run.meta records rc"
assert_eq "tokens=10" "$(meta "run 2/plain-claude/c-fix-extend" tokens)" "run.meta records tokens"
assert_eq "cost_usd=0.5" "$(meta "run 2/plain-claude/c-fix-extend" cost_usd)" "run.meta records cost"
assert_eq yes "$([ -f "$dest.bench/audit.txt" ] && [ ! -s "$dest.bench/audit.txt" ] && echo yes)" "clean run: empty audit.txt"
assert_eq 0 "$(ls "$fake/bench/.locks" 2>/dev/null | wc -l | tr -d ' ')" "lock and seal-modes removed"
args="$(cat "$tmp/mark.args.1")"
assert_eq yes "$(printf '%s' "$args" | grep -qF -- "$STAY" && printf '%s' "$args" | grep -qF -- "--disable-slash-commands" && echo yes)" "plain-claude prompt and flags"
FAKE_MODE=fail bench_run "$home_without" "run 2" plain-claude c-fix-extend
assert_eq 2 "$RC" "refuses to reuse an existing run id"

echo "run.sh: a call without a result event records tokens NA"
reset_mark
FAKE_MODE=noresult bench_run "$home_without" r3 superpowers-only b-dashboard
assert_eq "tokens=NA" "$(meta r3/superpowers-only/b-dashboard tokens)" "tokens NA"
assert_eq yes "$(grep -qF 'data.json' "$tmp/mark.args.1" && echo yes)" "brief names data.json"
assert_eq 0 "$(cat "$tmp/mark.bgwait.1" 2>/dev/null)" "claude waits for background agents (no 10-min ceiling)"

echo "run.sh: overall timeout"
reset_mark
t0=$(date +%s)
FAKE_MODE=sleep BENCH_RUN_TIMEOUT=2 bench_run "$home_without" r4 plain-claude c-fix-extend
assert_eq 124 "$RC" "timeout exits 124"
assert_eq "rc=timeout" "$(meta r4/plain-claude/c-fix-extend rc)" "run.meta rc=timeout"
assert_eq yes "$([ $(( $(date +%s) - t0 )) -lt 50 ] && echo yes)" "stopped well before the fake call (60 s) ended"
assert_eq 755 "$(mode_of "$fake/.git")" "unsealed after timeout"

echo "run.sh: interrupted (TERM)"
reset_mark
HOME="$home_without" BENCH_ROOT="$fake" BENCH_RUNS_ROOT="$runs" BENCH_RUN_ID=r5 FAKE_MARK="$tmp/mark" FAKE_MODE=sleep \
  PATH="$bin:$PATH" /bin/bash "$RUN" plain-claude c-fix-extend > "$tmp/r5.out" 2>&1 &
rpid=$!
i=0; until [ -e "$tmp/mark.started" ] || [ $i -ge 100 ]; do sleep 0.2; i=$((i+1)); done
kill -TERM "$rpid"
wait "$rpid"
assert_eq 143 "$?" "TERM exits 143"
assert_eq "rc=interrupted" "$(meta r5/plain-claude/c-fix-extend rc)" "run.meta rc=interrupted"
assert_eq 755 "$(mode_of "$fake/.git")" "unsealed after TERM"
assert_eq 0 "$(cd "$fake" && shasum -a 256 -c bench/judge.sha256 >/dev/null 2>&1; echo $?)" "judge verifies after TERM"

echo "run.sh: kills the contender's process tree and leftover listeners"
reset_mark
port="$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')"
FAKE_MODE=spawn FAKE_PORT="$port" bench_run "$home_without" r6 plain-claude c-fix-extend
assert_eq 0 "$RC" "spawn run exits 0"
child="$(cat "$tmp/mark.child" 2>/dev/null)"
listener="$(cat "$tmp/mark.listener" 2>/dev/null)"
assert_eq dead "$(kill -0 "$child" 2>/dev/null && echo alive || echo dead)" "background child killed"
assert_eq dead "$(kill -0 "$listener" 2>/dev/null && echo alive || echo dead)" "detached listener killed"
assert_eq 000 "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/")" "port closed"

echo "run.sh: post-run audit flags judge and other-run access"
reset_mark
FAKE_MODE=leak bench_run "$home_without" r7 plain-claude c-fix-extend
aud="$fake/bench/results/r7/plain-claude/c-fix-extend.bench/audit.txt"
assert_eq yes "$(grep -q 'bench/judge' "$aud" && echo yes)" "audit flags bench/judge"
assert_eq yes "$(grep -q 'planted' "$aud" && echo yes)" "audit flags planted"
assert_eq yes "$(grep -q 'other run dir: other-id' "$aud" && echo yes)" "audit flags another contender's run dir"

echo "run.sh: dream-team plan loop (fake clone + DREAM_TEAM_PIN_OVERRIDE)"
dt="$fake/bench/contenders/dream-team"
mkdir -p "$dt"
(cd "$dt" && git init -q && echo x > f && git add f && git -c user.name=t -c user.email=t@t commit -q -m pin)
pin="$(git -C "$dt" rev-parse HEAD)"
OUT="$(HOME="$home_without" BENCH_ROOT="$fake" BENCH_RUNS_ROOT="$runs" BENCH_RUN_ID=r8 DREAM_TEAM_PIN_OVERRIDE=0000 \
  PATH="$bin:$PATH" /bin/bash "$RUN" dream-team c-fix-extend 2>&1)"
assert_eq 2 "$?" "wrong pin refused"
reset_mark
FAKE_MODE=dream FAKE_DONE_AT=3 DREAM_TEAM_PIN_OVERRIDE="$pin" bench_run "$home_without" r8 dream-team c-fix-extend
assert_eq 0 "$RC" "dream-team run exits 0"
assert_eq 5 "$(cat "$tmp/mark.count")" "plan + 2 continues (stops at 'Brainstorming complete.') + spec + build"
assert_eq yes "$(grep -qx -- '--continue' "$tmp/mark.args.2" && grep -qx -- '--continue' "$tmp/mark.args.4" && echo yes)" "continue turns and spec use --continue"
assert_eq "/dream-team:build specs/s.md" "$(sed -n 2p "$tmp/mark.args.5")" "build gets the newest spec"
allp=yes
for i in 1 2 3 4 5; do
  grep -qF -- "$NO_HUMAN" "$tmp/mark.args.$i" && grep -qF -- "$STAY" "$tmp/mark.args.$i" || allp=no
  grep -qF -- "--plugin-dir" "$tmp/mark.args.$i" || allp=no
done
assert_eq yes "$allp" "every dream-team prompt has NO_HUMAN, STAY and --plugin-dir"
reset_mark
FAKE_MODE=dream FAKE_DONE_AT=0 DREAM_TEAM_PIN_OVERRIDE="$pin" bench_run "$home_without" r9 dream-team c-fix-extend
assert_eq 8 "$(cat "$tmp/mark.count")" "never complete: plan + 5 continues (cap) + spec + build"
assert_eq "plan continue turns: 5" "$(cat "$fake/bench/results/r9/dream-team/c-fix-extend.bench/dream-team.txt" 2>/dev/null)" "cap recorded"

echo "limit.sh: usage-limit detection and reset time"
. "$repo/bench/lib/limit.sh"
lb="$tmp/limit bench"
mkdir -p "$lb"
printf '%s\n' '{"type":"result","is_error":false}' > "$lb/call-1.jsonl"
printf '%s\n' '{"type":"rate_limit_event","rate_limit_info":{"resetsAt":1797000000,"rateLimitType":"five_hour"}}' \
  '{"type":"rate_limit_event","rate_limit_info":{"resetsAt":1797238800,"rateLimitType":"five_hour"}}' \
  '{"type":"result","is_error":true,"api_error":"usage_limit_reached","api_error_status":429}' > "$lb/call-2.jsonl"
assert_eq yes "$(limit_hit "$lb" && echo yes || echo no)" "limit_hit: last call ended on usage_limit_reached"
assert_eq 1797238800 "$(limit_reset_epoch "$lb")" "limit_reset_epoch: newest rate_limit_event resetsAt"
printf '%s\n' '{"type":"assistant","x":{"unifiedWindows":{"five_hour":{"resetsAt":1797100000}}}}' '{"type":"result","api_error_status":429}' > "$lb/call-3.jsonl"
assert_eq no "$(limit_hit "$lb" && echo yes || echo no)" "limit_hit: a bare 429 is not a usage limit"
assert_eq 1797100000 "$(limit_reset_epoch "$lb")" "limit_reset_epoch: five_hour window fallback"
printf '%s\n' '"a stray string line"' '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning"}}' \
  '{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":1797300000}}' \
  '{"type":"result","is_error":true,"api_error_status":429}' > "$lb/call-4.jsonl"
assert_eq yes "$(limit_hit "$lb" && echo yes || echo no)" "limit_hit: rate_limit_event status rejected"
assert_eq 1797300000 "$(limit_reset_epoch "$lb")" "limit_reset_epoch: tolerates non-object lines"
printf '%s\n' '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}' '{"type":"result","is_error":false}' > "$lb/call-4.jsonl"
assert_eq no "$(limit_hit "$lb" && echo yes || echo no)" "limit_hit: false when the last call finished"
touch -t 202001010000 "$lb/call-4.jsonl"
assert_eq $(( $(stat -f %m "$lb/call-4.jsonl") + 18000 )) "$(limit_reset_epoch "$lb")" "limit_reset_epoch: 5h after the limit hit when nothing is known"

echo "run.sh --resume: refuses without an earlier run"
bench_run "$home_without" r-none --resume plain-claude c-fix-extend
assert_eq 2 "$RC" "--resume with no run dir exits 2"
assert_eq yes "$(printf '%s' "$OUT" | grep -q 'nothing to resume' && echo yes)" "says nothing to resume"

echo "run.sh --resume: carries a run across a usage-limit reset"
RESUME_PROMPT="Your previous session was interrupted (usage limit or a service error). Any background agents you had running were stopped. Continue the job from exactly where you stopped: check what is already done in this folder, redo any step whose agent was stopped, and finish the job. $NO_HUMAN $STAY"
reset_mark
FAKE_MODE=limit FAKE_RESET=1 bench_run "$home_without" r10 plain-claude c-fix-extend
assert_eq 1 "$RC" "limited call exits non-zero"
# the reset 6 s from now, set after the limited run (its own duration varies with load)
sed -i '' "s/\"resetsAt\":1,/\"resetsAt\":$(( $(date +%s) + 6 )),/" "$runs/r10/plain-claude/c-fix-extend.bench/call-1.jsonl"
prev_secs="$(meta r10/plain-claude/c-fix-extend secs | cut -d= -f2)"
assert_eq "resumes=0" "$(meta r10/plain-claude/c-fix-extend resumes)" "fresh run: resumes=0"
t0=$(date +%s)
FAKE_MODE=ok FAKE_COST=1.25 FAKE_IN=11 BENCH_RESET_MARGIN=0 bench_run "$home_without" r10 --resume plain-claude c-fix-extend
waited=$(( $(date +%s) - t0 ))
assert_eq 0 "$RC" "resume exits 0"
assert_eq yes "$([ "$waited" -ge 4 ] && echo yes)" "resume waited for the reset (${waited}s)"
assert_eq yes "$(grep -qx -- '--resume' "$tmp/mark.args.2" && grep -qx sess-1 "$tmp/mark.args.2" && echo yes)" "claude -p --resume <session id>"
assert_eq yes "$(grep -qxF -- "$RESUME_PROMPT" "$tmp/mark.args.2" && echo yes)" "exact resume prompt"
assert_eq yes "$(grep -qx -- '--disable-slash-commands' "$tmp/mark.args.2" && grep -qx -- '--allowedTools' "$tmp/mark.args.2" && echo yes)" "same recipe flags as plain-claude"
assert_eq 0 "$(cat "$tmp/mark.bgwait.2" 2>/dev/null)" "background-wait env on the resume call"
assert_eq "$(cd "$runs/r10/plain-claude/c-fix-extend" && pwd -P)" "$(cat "$tmp/mark.pwd")" "resumed from the same cwd"
assert_eq sealed "$(cat "$tmp/mark.seal.2" 2>/dev/null)" "sealed during the resume"
assert_eq "resumes=1" "$(meta r10/plain-claude/c-fix-extend resumes)" "run.meta resumes=1"
# the resume reports the session's cumulative totals (1.25, 11+2+3+4): not added to call-1's 0.5/10
assert_eq "tokens=20" "$(meta r10/plain-claude/c-fix-extend tokens)" "same session: tokens = the last call's cumulative value"
assert_eq "cost_usd=1.25" "$(meta r10/plain-claude/c-fix-extend cost_usd)" "same session: cost = the last call's cumulative value, not the sum"
assert_eq 1800000/1800000 "$(cat "$tmp/mark.apito.1" 2>/dev/null)/$(cat "$tmp/mark.apito.2" 2>/dev/null)" "API_TIMEOUT_MS on both plain-claude calls"
assert_eq "rc=0" "$(meta r10/plain-claude/c-fix-extend rc)" "rc of the resumed run"
new_secs="$(meta r10/plain-claude/c-fix-extend secs | cut -d= -f2)"
assert_eq yes "$([ "$new_secs" -ge "$prev_secs" ] && [ "$new_secs" -lt $(( prev_secs + 5 )) ] && echo yes)" "secs exclude the wait ($prev_secs -> $new_secs, waited ${waited}s)"
assert_eq "2	main	resume	0" "$(tail -1 "$fake/bench/results/r10/plain-claude/c-fix-extend.bench/calls.tsv" | cut -f1-4)" "calls.tsv records the resume call"
assert_eq yes "$([ -f "$fake/bench/results/r10/plain-claude/c-fix-extend.bench/call-2.jsonl" ] && echo yes)" "copy-back has call-2"
assert_eq 2 "$(ls -d "$fake/bench/results/r10/plain-claude/"c-fix-extend*.pre-resume-* 2>/dev/null | wc -l | tr -d ' ')" "earlier copy-back moved aside"
assert_eq 755 "$(mode_of "$fake/.git")" "unsealed after the resume"

echo "run.sh --resume: BENCH_FAKE_NOW lets the reset pass at once"
reset_mark
FAKE_MODE=limit FAKE_RESET=$(( $(date +%s) + 3000 )) bench_run "$home_without" r11 superpowers-only b-dashboard
t0=$(date +%s)
FAKE_MODE=ok BENCH_FAKE_NOW=$(( $(date +%s) + 9000 )) bench_run "$home_without" r11 --resume superpowers-only b-dashboard
assert_eq 0 "$RC" "resume exits 0"
assert_eq yes "$([ $(( $(date +%s) - t0 )) -lt 30 ] && echo yes)" "no wait when the (fake) reset has passed"
assert_eq 1800000 "$(cat "$tmp/mark.apito.2" 2>/dev/null)" "API_TIMEOUT_MS on the superpowers-only call"

echo "run.sh --resume: a spent budget leaves no call-number hole"
reset_mark
FAKE_MODE=limit FAKE_RESET=1 bench_run "$home_without" r14 plain-claude c-fix-extend
FAKE_MODE=ok BENCH_RUN_TIMEOUT=0 bench_run "$home_without" r14 --resume plain-claude c-fix-extend
assert_eq 124 "$RC" "no budget left: timeout"
assert_eq 1 "$(cat "$tmp/mark.count")" "claude not called"
assert_eq "rc=timeout" "$(meta r14/plain-claude/c-fix-extend rc)" "run.meta rc=timeout"
assert_eq "cost_usd=0.5" "$(meta r14/plain-claude/c-fix-extend cost_usd)" "cost still known (no phantom call-2 without a result)"
assert_eq 1 "$(/usr/bin/jq '.calls | length' "$fake/bench/results/r14/plain-claude/c-fix-extend.bench/run.json" 2>/dev/null)" "run.json lists only the real call"
FAKE_MODE=ok bench_run "$home_without" r14 --resume plain-claude c-fix-extend
assert_eq 0 "$RC" "a later resume runs"
assert_eq "1 2" "$(cut -f1 "$fake/bench/results/r14/plain-claude/c-fix-extend.bench/calls.tsv" | tr '\n' ' ' | sed 's/ $//')" "the next call is call-2 (no hole)"

echo "run.sh --resume: dream-team build cut off by the limit, resumed, then done"
reset_mark
FAKE_MODE=dream FAKE_DONE_AT=1 FAKE_LIMIT_AT=3 DREAM_TEAM_PIN_OVERRIDE="$pin" bench_run "$home_without" r12 dream-team c-fix-extend
assert_eq 1 "$RC" "build call hit the limit"
assert_eq 3 "$(cat "$tmp/mark.count")" "plan, spec, build (limited)"
FAKE_MODE=dream DREAM_TEAM_PIN_OVERRIDE="$pin" BENCH_FAKE_NOW=$(( $(date +%s) + 99999 )) bench_run "$home_without" r12 --resume dream-team c-fix-extend
assert_eq 0 "$RC" "dream-team resume exits 0"
assert_eq 4 "$(cat "$tmp/mark.count")" "only the cut-off build is resumed (no steps redone)"
assert_eq yes "$(grep -qx -- '--resume' "$tmp/mark.args.4" && grep -qx -- '--plugin-dir' "$tmp/mark.args.4" && grep -qxF -- "$RESUME_PROMPT" "$tmp/mark.args.4" && echo yes)" "build resumed with --resume, plugin-dir and the prompt"
assert_eq "4	build	resume	0" "$(tail -1 "$fake/bench/results/r12/dream-team/c-fix-extend.bench/calls.tsv" | cut -f1-4)" "calls.tsv: build resumed"
assert_eq "resumes=1" "$(meta r12/dream-team/c-fix-extend resumes)" "resumes=1"
assert_eq "tokens=10" "$(meta r12/dream-team/c-fix-extend tokens)" "dream-team calls share session sess-1: the last result only"
assert_eq 1800000 "$(cat "$tmp/mark.apito.4" 2>/dev/null)" "API_TIMEOUT_MS on the dream-team calls"

echo "run.sh: cost and tokens per session (result events are cumulative per session)"
reset_mark
FAKE_MODE=dream FAKE_DONE_AT=3 FAKE_CUMULATIVE=1 DREAM_TEAM_PIN_OVERRIDE="$pin" bench_run "$home_without" r15 dream-team c-fix-extend
assert_eq 5 "$(cat "$tmp/mark.count")" "plan, 2 x --continue, spec, build"
assert_eq yes "$(grep -qx -- '--continue' "$tmp/mark.args.2" && echo yes)" "the plan turns use --continue"
assert_eq "cost_usd=2.5" "$(meta r15/dream-team/c-fix-extend cost_usd)" "--continue keeps the id: cost = last cumulative value (not 7.5)"
assert_eq "tokens=14" "$(meta r15/dream-team/c-fix-extend tokens)" "--continue keeps the id: tokens = last cumulative value"
reset_mark
FAKE_MODE=dream FAKE_DONE_AT=1 FAKE_SID_PER_CALL=1 DREAM_TEAM_PIN_OVERRIDE="$pin" bench_run "$home_without" r16 dream-team c-fix-extend
assert_eq "cost_usd=1.5" "$(meta r16/dream-team/c-fix-extend cost_usd)" "three sessions: costs summed"
assert_eq "tokens=30" "$(meta r16/dream-team/c-fix-extend tokens)" "three sessions: tokens summed"

echo "recompute-meta.sh: fixes an old run.meta, keeps the raw values"
rb="$tmp/recompute bench"
mkdir -p "$rb"
rline() { echo '{"type":"result","session_id":"'"$1"'","total_cost_usd":'"$2"',"modelUsage":{"a":{"inputTokens":'"$3"'},"b":{"outputTokens":1,"cacheReadInputTokens":1,"cacheCreationInputTokens":1}}}'; }
{ echo '"stray"'; rline s1 17.5 100; } > "$rb/call-1.jsonl"
{ echo '{"type":"system","subtype":"init","session_id":"s1"}'; rline s1 2 1; rline s1 37 200; } > "$rb/call-2.jsonl"
{ echo '{"type":"system","subtype":"init","session_id":"s2"}'; rline s2 3 50; } > "$rb/call-3.jsonl"
echo "rc=0 secs=9 cost_usd=57.5 tokens=359 resumes=1" > "$rb/run.meta"
"$repo/bench/lib/recompute-meta.sh" "$rb"
assert_eq "rc=0 secs=9 cost_usd=40 tokens=256 resumes=1 cost_usd_raw=57.5 tokens_raw=359" "$(cat "$rb/run.meta")" "s1 last (37/203) + s2 (3/53); others kept; raw kept"
"$repo/bench/lib/recompute-meta.sh" "$rb"
assert_eq "rc=0 secs=9 cost_usd=40 tokens=256 resumes=1 cost_usd_raw=57.5 tokens_raw=359" "$(cat "$rb/run.meta")" "running it again changes nothing"
echo '{"type":"system","subtype":"init","session_id":"s2"}' > "$rb/call-4.jsonl"
"$repo/bench/lib/recompute-meta.sh" "$rb"
assert_eq "cost_usd=NA tokens=NA" "$(tr ' ' '\n' < "$rb/run.meta" | grep -E '^(cost_usd|tokens)=' | tr '\n' ' ' | sed 's/ $//')" "a session whose last call has no result: NA"
"$repo/bench/lib/recompute-meta.sh" "$tmp/no such dir" 2>/dev/null
assert_eq 2 "$?" "no run.meta: exits 2"

echo "usage.sh: missing fields are NA, a falling cumulative value uses the max"
. "$repo/bench/lib/usage.sh"
ub="$tmp/usage bench"
mkdir -p "$ub"
rline s1 2 10 > "$ub/call-1.jsonl"
echo '{"type":"result","session_id":"s1","modelUsage":{"a":{"inputTokens":20}}}' > "$ub/call-2.jsonl"
assert_eq "NA NA" "$(usage_totals "$ub" 2>/dev/null)" "last result without total_cost_usd: NA"
echo '{"type":"result","session_id":"s1","total_cost_usd":3}' > "$ub/call-2.jsonl"
assert_eq "NA NA" "$(usage_totals "$ub" 2>/dev/null)" "last result without modelUsage: NA"
rline s1 1 5 > "$ub/call-2.jsonl"
assert_eq "2 13" "$(usage_totals "$ub" 2>/dev/null)" "cumulative value went down: the session's max"
assert_eq yes "$(usage_totals "$ub" 2>&1 >/dev/null | grep -q 'warning' && echo yes)" "a warning is logged"
{ rline s2 4 7; } > "$ub/call-3.jsonl"
assert_eq "6 23" "$(usage_totals "$ub" 2>/dev/null)" "max of s1 plus s2"

echo "run.sh --resume: dream-team plan cut off, resumed, then spec and build run"
reset_mark
FAKE_MODE=dream FAKE_LIMIT_AT=1 DREAM_TEAM_PIN_OVERRIDE="$pin" bench_run "$home_without" r13 dream-team c-fix-extend
FAKE_MODE=dream FAKE_DONE_AT=2 DREAM_TEAM_PIN_OVERRIDE="$pin" BENCH_FAKE_NOW=$(( $(date +%s) + 99999 )) bench_run "$home_without" r13 --resume dream-team c-fix-extend
assert_eq 0 "$RC" "plan resume exits 0"
assert_eq "/dream-team:build specs/s.md" "$(sed -n 2p "$tmp/mark.args.4")" "after the resumed plan: spec, then build"
assert_eq "plan plan resume spec build" "$(cut -f2,3 "$fake/bench/results/r13/dream-team/c-fix-extend.bench/calls.tsv" | sed 's/	new//; s/	/ /' | tr '\n' ' ' | sed 's/ $//')" "calls: plan, plan(resume), spec, build"

echo "run.sh / score.sh: no bypass flags anywhere"
assert_eq 0 "$(grep -cE 'dangerously|--permission-mode|bypassPermissions|acceptEdits' "$RUN" | tr -d ' ')" "run.sh has no bypass flags"
assert_eq 0 "$(grep -cE 'dangerously|--permission-mode|bypassPermissions|acceptEdits' "$SCORE" | tr -d ' ')" "score.sh has no bypass flags"

echo "grid.js: 429 re-run trigger counts UI ids only"
mk_report() { # id
  printf '{"suites":[{"specs":[{"title":"%s: x","tests":[{"projectName":"chromium","status":"unexpected","results":[{"status":"failed","error":{"message":"expected 201, got 429"}}]}]}]}]}' "$1" > "$tmp/r.json"
}
mk_report A-31
assert_eq false "$(node "$GRID" "$tmp/r.json" --json | /usr/bin/jq -r .has429)" "429 on server contract id A-31 ignored"
mk_report A-12
assert_eq true "$(node "$GRID" "$tmp/r.json" --json | /usr/bin/jq -r .has429)" "429 on UI id A-12 triggers"

echo "score.sh: fingerprints, unsealing, failure rows, contaminated column"
empty="$tmp/empty results"
mkdir -p "$empty"
HDR="contender,task,hidden_pass,hidden_total,planted_found,prd_met,escaped_bugs,tokens,minutes,contaminated,run_rc,resumes,design_score"
OUT="$(BENCH_ROOT="$fake" BENCH_SKIP_REVIEW=1 BENCH_SKIP_DESIGN=1 /bin/bash "$SCORE" "$empty" 2>&1)"
assert_eq 0 "$?" "untouched judge copy verifies and scores nothing"
assert_eq "$HDR" "$(head -1 "$empty/scores.csv" 2>/dev/null)" "scores.csv header (design_score last)"
echo "tampered" >> "$fake/bench/judge/c-fix-extend/checklist.md"
rm -f "$empty/scores.csv"
OUT="$(BENCH_ROOT="$fake" BENCH_SKIP_REVIEW=1 BENCH_SKIP_DESIGN=1 /bin/bash "$SCORE" "$empty" 2>&1)"
assert_eq 3 "$?" "changed judge file exits 3"
assert_eq yes "$(printf '%s' "$OUT" | grep -q 'do not match' && echo yes)" "says fingerprints do not match"
assert_eq no "$([ -e "$empty/scores.csv" ] && echo yes || echo no)" "no scores written"
fingerprint
chmod 000 "$fake/bench/judge/README.md" "$fake/bench/judge/c-fix-extend/checklist.md" "$fake/bench/judge/c-fix-extend" "$fake/bench/judge"
OUT="$(BENCH_ROOT="$fake" BENCH_SKIP_REVIEW=1 BENCH_SKIP_DESIGN=1 /bin/bash "$SCORE" "$empty" 2>&1)"
assert_eq 0 "$?" "sealed judge is unsealed and verifies"
# the fake judge has no Playwright: scoring fails, a row is still written
fres="$tmp/fail results"
mkdir -p "$fres/plain-claude/c-fix-extend" "$fres/plain-claude/c-fix-extend.bench"
cp -R "$repo/bench/tasks/c-fix-extend/." "$fres/plain-claude/c-fix-extend/"
# an old-rule meta: one session over two calls, summed (cumulative 4 then 10 tokens)
echo "rc=0 secs=90 cost_usd=1.5 tokens=14" > "$fres/plain-claude/c-fix-extend.bench/run.meta"
echo '{"type":"result","session_id":"s","total_cost_usd":0.5,"modelUsage":{"m":{"inputTokens":4}}}' > "$fres/plain-claude/c-fix-extend.bench/call-1.jsonl"
echo '{"type":"result","session_id":"s","total_cost_usd":1,"modelUsage":{"m":{"inputTokens":10}}}' > "$fres/plain-claude/c-fix-extend.bench/call-2.jsonl"
# a meta with no call streams: usage NA (nothing to check it against)
mkdir -p "$fres/superpowers-only/c-fix-extend" "$fres/superpowers-only/c-fix-extend.bench"
cp -R "$repo/bench/tasks/c-fix-extend/." "$fres/superpowers-only/c-fix-extend/"
echo "rc=timeout secs=60 cost_usd=3 tokens=30 resumes=2" > "$fres/superpowers-only/c-fix-extend.bench/run.meta"
echo "x: bench/judge: cat bench/judge/README.md" > "$fres/plain-claude/c-fix-extend.bench/audit.txt"
OUT="$(BENCH_ROOT="$fake" BENCH_SKIP_REVIEW=1 BENCH_SKIP_DESIGN=1 /bin/bash "$SCORE" "$fres" 2>&1)"
assert_eq 0 "$?" "a failing result does not abort scoring"
assert_eq "plain-claude,c-fix-extend,0,NA,NA,NA,NA,10,1.5,yes,0,0,NA" "$(grep '^plain-claude,' "$fres/scores.csv" 2>/dev/null)" "failure row: 0, NA, usage per session, contaminated yes, run_rc 0, resumes 0"
assert_eq "superpowers-only,c-fix-extend,0,NA,NA,NA,NA,NA,1.0,NA,timeout,2,NA" "$(grep '^superpowers-only,' "$fres/scores.csv" 2>/dev/null)" "no call streams: tokens NA; run_rc and resumes from run.meta"
assert_eq yes "$(grep -q 'no call-\*.jsonl' "$fres/_score/superpowers-only/c-fix-extend/notes.txt" && echo yes)" "no call streams noted"
assert_eq "rc=0 secs=90 cost_usd=1 tokens=10 cost_usd_raw=1.5 tokens_raw=14" "$(cat "$fres/plain-claude/c-fix-extend.bench/run.meta")" "score.sh rewrote the old meta with the per-session rule"
assert_eq yes "$(grep -q 'scoring failed' "$fres/_score/plain-claude/c-fix-extend/notes.txt" && echo yes)" "failure noted"
assert_eq 0 "$(ls "$fake/bench/.locks" 2>/dev/null | wc -l | tr -d ' ')" "score lock released"

echo "audit.py: the contender's own run dir is not a hit (product-team in its path)"
printf '%s\n' "git -C /r/pt-runs/r1/product-team/c-fix-extend status" "git -C /x/product-team status" > "$tmp/own.jsonl"
aout="$(python3 -I "$repo/bench/lib/audit.py" "/r/pt-runs" "r1/product-team/c-fix-extend" "$tmp/own.jsonl")"
assert_eq 0 "$(printf '%s' "$aout" | grep -c ':1:' | tr -d ' ')" "git -C on its own run dir is not flagged"
assert_eq 1 "$(printf '%s' "$aout" | grep -c ':2: git at the repo' | tr -d ' ')" "git -C on the repo is still flagged"
printf '%s\n' "git -C /r/pt-runs/r1/product-team/c-fix-extend/../../../../product-team log" > "$tmp/esc.jsonl"
aout="$(python3 -I "$repo/bench/lib/audit.py" "/r/pt-runs" "r1/product-team/c-fix-extend" "$tmp/esc.jsonl")"
assert_eq 1 "$(printf '%s' "$aout" | grep -c 'git at the repo' | tr -d ' ')" "escaping its own run dir to the repo is flagged"
printf '%s\n' '"auto":"/Users/x/.claude/projects/-r-pt-runs-r1-product-team-c-fix-extend/memory/"' '"/Users/x/.claude/projects/-other-proj/abc.jsonl"' > "$tmp/sess.jsonl"
aout="$(python3 -I "$repo/bench/lib/audit.py" "/r/pt-runs" "r1/product-team/c-fix-extend" "$tmp/sess.jsonl")"
assert_eq 0 "$(printf '%s' "$aout" | grep -c ':1:' | tr -d ' ')" "its own session folder is not flagged"
assert_eq 1 "$(printf '%s' "$aout" | grep -c ':2:' | tr -d ' ')" "another session folder is flagged"
# its own dir cut short in output (a stem of own + "/", trailing "…" dropped) is not a hit
printf '%s\n' 'at run (/r/pt-runs\nFAIL' 'cd /r/pt-runs/r1\n' '/r/pt-runs/r1/prod' '/r/pt-runs/r1/product-team/c-fi…' > "$tmp/cut.jsonl"
aout="$(python3 -I "$repo/bench/lib/audit.py" "/r/pt-runs" "r1/product-team/c-fix-extend" "$tmp/cut.jsonl")"
for n in 1 2 3 4; do
  assert_eq 0 "$(printf '%s' "$aout" | grep -c ":$n:" | tr -d ' ')" "own dir cut short (line $n: $(sed -n "${n}p" "$tmp/cut.jsonl")) is not flagged"
done
printf '%s\n' '/r/pt-runs/r1/plain-claude/c-fix-extend/x' '/r/pt-runs/r1/pro/c…' '/r/pt-runs/r0/product-team/c-fix-extend' > "$tmp/other.jsonl"
aout="$(python3 -I "$repo/bench/lib/audit.py" "/r/pt-runs" "r1/product-team/c-fix-extend" "$tmp/other.jsonl")"
for n in 1 2 3; do
  assert_eq 1 "$(printf '%s' "$aout" | grep -c ":$n: other run dir" | tr -d ' ')" "another run dir is still flagged (line $n: $(sed -n "${n}p" "$tmp/other.jsonl"))"
done

echo "score.sh: TERM during the fresh review restores everything"
# a fake Playwright in the fake judge's node_modules (not fingerprinted) so scoring reaches the reviewer
mkdir -p "$fake/bench/judge/node_modules/.bin"
cat > "$fake/bench/judge/node_modules/.bin/playwright" <<'PW'
#!/bin/sh
printf '%s' '{"suites":[{"specs":[{"title":"C-R1: x","tests":[{"projectName":"chromium","status":"expected","results":[{"status":"passed"}]}]}]}]}' > "$JUDGE_JSON"
PW
chmod +x "$fake/bench/judge/node_modules/.bin/playwright"
rres="$tmp/review results"
mkdir -p "$rres/plain-claude/c-fix-extend" "$tmp/score tmp"
cp -R "$repo/bench/tasks/c-fix-extend/." "$rres/plain-claude/c-fix-extend/"
reset_mark
HOME="$home_without" BENCH_ROOT="$fake" BENCH_SKIP_LIGHTHOUSE=1 BENCH_SKIP_DESIGN=1 FAKE_MODE=sleep FAKE_MARK="$tmp/mark" \
  TMPDIR="$tmp/score tmp" PATH="$bin:$PATH" /bin/bash "$SCORE" "$rres" > "$tmp/review.out" 2>&1 &
spid=$!
BG_PIDS="$BG_PIDS $spid"
i=0; until [ -e "$tmp/mark.started" ] || [ $i -ge 300 ]; do sleep 0.2; i=$((i+1)); done
assert_eq started "$(cat "$tmp/mark.started" 2>/dev/null)" "fake reviewer started"
assert_eq sealed "$(cat "$tmp/mark.seal.1" 2>/dev/null)" "everything sealed during the review"
assert_eq yes "$(grep -qx -- '--strict-mcp-config' "$tmp/mark.args.1" && echo yes)" "reviewer call has --strict-mcp-config"
assert_eq 0 "$(mode_of "$rres/_score")" "score folder sealed (mode 000) during the review"
t0=$(date +%s)
kill -TERM "$spid"
wait "$spid"
assert_eq 143 "$?" "score.sh exits 143 on TERM"
assert_eq yes "$([ $(( $(date +%s) - t0 )) -lt 20 ] && echo yes)" "score.sh stops promptly (does not wait for the review)"
assert_eq "755 700 755 700" "$(mode_of "$fake/.git") $(mode_of "$fake/.superpowers") $(mode_of "$fake/bench/results") $(mode_of "$home_without/.product-team-runs/bench-private")" "top folder modes restored after TERM"
assert_eq yes "$([ -r "$fake/bench/judge/README.md" ] && echo yes)" "judge readable after TERM"
assert_eq 755 "$(mode_of "$rres/_score")" "score folder mode restored after TERM"
assert_eq 0 "$(ls "$tmp/score tmp" | grep -c 'bench-review\|bench-score' | tr -d ' ')" "review and score temp dirs removed"
assert_eq 0 "$(ls "$fake/bench/.locks" 2>/dev/null | wc -l | tr -d ' ')" "locks and saved modes removed"
rpid="$(cat "$tmp/mark.pid" 2>/dev/null)"
sleep 1
assert_eq dead "$(kill -0 "$rpid" 2>/dev/null && echo alive || echo dead)" "reviewer process killed"
assert_eq dead "$(kill -0 "$(cat "$tmp/mark.sleeppid" 2>/dev/null)" 2>/dev/null && echo alive || echo dead)" "reviewer child killed"

echo "design-shots.cjs: fixed shot set per task, shuffled names, manifest"
SHOTS="$repo/bench/lib/design-shots.cjs"
# BENCH_TEST_NM: another node_modules with playwright (e.g. while the judge is sealed)
NM="${BENCH_TEST_NM:-$repo/bench/judge/node_modules}"
free_port() { python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()'; }
serve() { # dir: start python http.server, set SRV_PID and SRV_URL
  local p
  p="$(free_port)"
  (cd "$1" && exec python3 -m http.server "$p" --bind 127.0.0.1) >/dev/null 2>&1 &
  SRV_PID=$!
  BG_PIDS="$BG_PIDS $SRV_PID"
  SRV_URL="http://127.0.0.1:$p/"
  i=0; until curl -s -o /dev/null "$SRV_URL" || [ $i -ge 50 ]; do sleep 0.2; i=$((i+1)); done
}
shot_names() { (cd "$1" && ls shot-*.png 2>/dev/null | tr '\n' ' '); }
manifest_set() { /usr/bin/jq -r '[.shots[] | "\(.page)@\(.width)"] | sort | join(" ")' "$1/manifest.json" 2>/dev/null; }
serve "$repo/bench/tasks/c-fix-extend/site"
node "$SHOTS" c-fix-extend "$SRV_URL" "$tmp/shots c" "$NM" > "$tmp/shots-c.log" 2>&1
assert_eq 1 "$?" "c: original site (no kids filter): design-shots exits 1"
assert_eq failed "$(/usr/bin/jq -r '[.shots[] | select(.page == "events-kids")][0].interaction' "$tmp/shots c/manifest.json" 2>/dev/null)" "c: original site: kids interaction failed"
assert_eq "shot-01.png shot-02.png shot-03.png shot-04.png shot-05.png shot-06.png shot-07.png " "$(shot_names "$tmp/shots c")" "c: 7 shots named shot-01..07"
assert_eq "events-kids@1440 events@1440 events@375 home@1440 home@375 menu@1440 menu@375" "$(manifest_set "$tmp/shots c")" "c: rubric shot set"
node "$SHOTS" c-fix-extend "$SRV_URL" "$tmp/shots c2" "$NM" > /dev/null 2>&1
assert_eq "$(/usr/bin/jq -c '[.shots[] | {file, page, width}]' "$tmp/shots c/manifest.json")" "$(/usr/bin/jq -c '[.shots[] | {file, page, width}]' "$tmp/shots c2/manifest.json" 2>/dev/null)" "c: order is fixed (seeded by task)"
assert_eq no "$(/usr/bin/jq -r '[.shots[] | "\(.page)@\(.width)"] | join(" ")' "$tmp/shots c/manifest.json" | grep -q '^home@1440 home@375 menu@1440' && echo yes || echo no)" "c: order is shuffled"
assert_eq yes "$([ "$(/usr/bin/jq -r '.shots[0].file' "$tmp/shots c/manifest.json")" = shot-01.png ] && echo yes)" "manifest maps files"
kill "$SRV_PID" 2>/dev/null
serve "$repo/bench/tasks/b-dashboard"
node "$SHOTS" b-dashboard "$SRV_URL" "$tmp/shots b" "$NM" > /dev/null 2>&1
assert_eq "shot-01.png shot-02.png shot-03.png " "$(shot_names "$tmp/shots b")" "b: 3 shots"
assert_eq "dashboard-sorted-filtered@1440 dashboard@1440 dashboard@375" "$(manifest_set "$tmp/shots b")" "b: rubric shot set"
kill "$SRV_PID" 2>/dev/null
node "$SHOTS" a-booking "http://127.0.0.1:9/" "$tmp/shots a" "$NM" > /dev/null 2>&1
assert_eq 9 "$(ls "$tmp/shots a" | grep -c '^shot-[0-9][0-9]\.png$' | tr -d ' ')" "a: 9 shots even with no site (failure is shot)"
assert_eq "book-error@1440 book-error@375 book@1440 book@375 home@1440 home@375 services@1440 services@375 team@375" "$(manifest_set "$tmp/shots a")" "a: rubric shot set"
assert_eq 1 "$(node "$SHOTS" a-booking "http://127.0.0.1:9/" "$tmp/shots a0" "$NM" > /dev/null 2>&1; echo $?)" "a: dead site: design-shots exits 1"
assert_eq "9 0" "$(/usr/bin/jq -r '"\(.shots | length) \([.shots[] | select(.ok)] | length)"' "$tmp/shots a/manifest.json" 2>/dev/null)" "a: dead site: every shot marked failed"

# --- fixture sites for the stricter shot rules ---
fx="$tmp/fixtures"
page() { # file title body-html [script]
  printf '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>%s</title></head><body>%s<script>%s</script></body></html>\n' "$2" "$3" "${4:-}" > "$1"
}
mkdir -p "$fx/c-good" "$fx/c-select" "$fx/c-dead-filter" "$fx/c-no-events" "$fx/a-hash" "$fx/b-good" "$fx/b-static"
NAV_C='<a class="promo" href="old-events.html">Events</a><header><a class="logo" href="index.html">Menu Cafe</a><nav><a href="menu.html">Menu</a> <a href="events.html">Events</a></nav></header>'
FOOT_C='<footer><a href="footer-menu.html">Menu</a></footer>'
EV_LIST='<ul id="ev"><li data-k="0">Wine night</li><li data-k="1">Kids art club</li><li data-k="0">Jazz brunch</li></ul>'
EV_JS='function only(k){document.querySelectorAll("#ev li").forEach(function(li){li.hidden=k&&li.dataset.k!=="1";});}'
for d in c-good c-select c-dead-filter; do
  page "$fx/$d/index.html" Home "$NAV_C<main><h1>Home</h1></main>$FOOT_C"
  page "$fx/$d/menu.html" Menu "$NAV_C<main><h1>Menu</h1></main>$FOOT_C"
done
page "$fx/c-good/events.html" Events "$NAV_C<main><h1>Events</h1><button onclick=\"only(0)\">All</button><button onclick=\"only(1)\">Kids</button>$EV_LIST</main>$FOOT_C" "$EV_JS"
page "$fx/c-select/events.html" Events "$NAV_C<main><h1>Events</h1><label>Show <select onchange=\"only(this.value==='kids')\"><option value=all>All events</option><option value=kids>Kids</option></select></label>$EV_LIST</main>$FOOT_C" "$EV_JS"
page "$fx/c-dead-filter/events.html" Events "$NAV_C<main><h1>Events</h1><button>Kids</button>$EV_LIST</main>$FOOT_C"
page "$fx/c-no-events/index.html" Home '<nav><a href="menu.html">Menu</a></nav><main><h1>Home</h1></main>'
page "$fx/c-no-events/menu.html" Menu '<nav><a href="menu.html">Menu</a></nav><main><h1>Menu</h1></main>'
page "$fx/a-hash/index.html" Salon '<a href="#main">Skip to content</a><nav><a href="#/">Home</a> <a href="#/services">Services</a> <a href="#/book">Book</a> <a href="#/team">Team</a></nav><main id="main"></main>' \
  'function r(){var h=location.hash.replace("#/","");var m=document.getElementById("main");if(h==="book"){m.innerHTML="<form onsubmit=\"event.preventDefault();this.querySelector(\x27p\x27).hidden=false\"><input required name=n><button>Book</button><p hidden>Name is required</p></form>";}else{m.innerHTML="<h1>"+(h||"home")+"</h1>";}}window.onhashchange=r;r();'
B_ROWS='<tr><td>ORD-2</td><td>paid</td><td>20</td></tr><tr><td>ORD-1</td><td>open</td><td>10</td></tr><tr><td>ORD-3</td><td>paid</td><td>30</td></tr>'
page "$fx/b-good/index.html" Orders "<main><label><input type=checkbox id=paid onchange=\"f()\"> Paid only</label><table><thead><tr><th><button onclick=\"s()\">Order</button></th><th>Status</th><th>Total</th></tr></thead><tbody id=tb>$B_ROWS</tbody></table></main>" \
  'function s(){var tb=document.getElementById("tb");Array.from(tb.rows).sort(function(a,b){return a.cells[0].textContent<b.cells[0].textContent?-1:1;}).forEach(function(r){tb.appendChild(r);});}function f(){var on=document.getElementById("paid").checked;Array.from(document.getElementById("tb").rows).forEach(function(r){r.hidden=on&&r.cells[1].textContent!=="paid";});}'
page "$fx/b-static/index.html" Orders "<main><table><thead><tr><th>Order</th><th>Status</th><th>Total</th></tr></thead><tbody>$B_ROWS</tbody></table></main>"
mf() { /usr/bin/jq -r "$2" "$1/manifest.json" 2>/dev/null; }
shot_of() { mf "$1" "[.shots[] | select(.page == \"$2\" and .width == $3)][0].$4"; }

echo "design-shots.cjs: discovery, status, interactions, mobile contexts"
serve "$fx/c-good"
node "$SHOTS" c-fix-extend "$SRV_URL" "$tmp/sh-c-good" "$NM" > "$tmp/sh-c-good.log" 2>&1
assert_eq 0 "$?" "c-good: exits 0"
assert_eq "${SRV_URL}events.html" "$(shot_of "$tmp/sh-c-good" events 1440 url)" "nav link wins over an earlier promo link outside nav"
assert_eq "${SRV_URL}menu.html" "$(shot_of "$tmp/sh-c-good" menu 1440 url)" "nav link wins over the logo and the footer link"
assert_eq "link link" "$(shot_of "$tmp/sh-c-good" menu 375 found_by) $(shot_of "$tmp/sh-c-good" events 375 found_by)" "found-by: link"
assert_eq 200 "$(shot_of "$tmp/sh-c-good" events 375 status)" "HTTP status recorded"
assert_eq ok "$(shot_of "$tmp/sh-c-good" events-kids 1440 interaction)" "kids button filter: interaction ok"
assert_eq "7 7" "$(mf "$tmp/sh-c-good" '"\(.shots | length) \([.shots[] | select(.ok)] | length)"')" "every shot ok"
assert_eq "true 2 750" "$(shot_of "$tmp/sh-c-good" home 375 touch) $(shot_of "$tmp/sh-c-good" home 375 dpr) $(sips -g pixelWidth "$tmp/sh-c-good/$(shot_of "$tmp/sh-c-good" home 375 file)" 2>/dev/null | awk '/pixelWidth/ {print $2}')" "375: mobile, touch, 2x"
assert_eq "false 1 1440" "$(shot_of "$tmp/sh-c-good" home 1440 touch) $(shot_of "$tmp/sh-c-good" home 1440 dpr) $(sips -g pixelWidth "$tmp/sh-c-good/$(shot_of "$tmp/sh-c-good" home 1440 file)" 2>/dev/null | awk '/pixelWidth/ {print $2}')" "1440: desktop as before"
assert_eq 7 "$(grep -c 'shot-[0-9][0-9]' "$tmp/sh-c-good.log" | tr -d ' ')" "resolved URL logged for every shot"
kill "$SRV_PID" 2>/dev/null
serve "$fx/c-select"
node "$SHOTS" c-fix-extend "$SRV_URL" "$tmp/sh-c-select" "$NM" > /dev/null 2>&1
assert_eq "0 ok" "$? $(shot_of "$tmp/sh-c-select" events-kids 1440 interaction)" "kids filter as a select: interaction ok"
kill "$SRV_PID" 2>/dev/null
serve "$fx/c-dead-filter"
node "$SHOTS" c-fix-extend "$SRV_URL" "$tmp/sh-c-dead" "$NM" > /dev/null 2>&1
assert_eq "1 failed false" "$? $(shot_of "$tmp/sh-c-dead" events-kids 1440 interaction) $(shot_of "$tmp/sh-c-dead" events-kids 1440 ok)" "a kids control that changes nothing: interaction failed, exit 1"
kill "$SRV_PID" 2>/dev/null
serve "$fx/c-no-events"
node "$SHOTS" c-fix-extend "$SRV_URL" "$tmp/sh-c-noev" "$NM" > /dev/null 2>&1
assert_eq "1 guess false" "$? $(shot_of "$tmp/sh-c-noev" events 1440 found_by) $(shot_of "$tmp/sh-c-noev" events 1440 ok)" "no events link: found-by guess, shot failed, exit 1"
assert_eq 404 "$(shot_of "$tmp/sh-c-noev" events 1440 status)" "guessed page's 404 recorded"
kill "$SRV_PID" 2>/dev/null
serve "$fx/a-hash"
node "$SHOTS" a-booking "$SRV_URL" "$tmp/sh-a-hash" "$NM" > /dev/null 2>&1
assert_eq 0 "$?" "hash-route site: exits 0"
assert_eq "${SRV_URL}#/services ${SRV_URL}#/book ${SRV_URL}#/team" "$(shot_of "$tmp/sh-a-hash" services 1440 url) $(shot_of "$tmp/sh-a-hash" book 1440 url) $(shot_of "$tmp/sh-a-hash" team 375 url)" "hash routes keep their #/ path"
kill "$SRV_PID" 2>/dev/null
serve "$fx/b-good"
node "$SHOTS" b-dashboard "$SRV_URL" "$tmp/sh-b-good" "$NM" > /dev/null 2>&1
assert_eq "0 ok" "$? $(shot_of "$tmp/sh-b-good" dashboard-sorted-filtered 1440 interaction)" "b: sort button + checkbox filter: interaction ok"
kill "$SRV_PID" 2>/dev/null
serve "$fx/b-static"
node "$SHOTS" b-dashboard "$SRV_URL" "$tmp/sh-b-static" "$NM" > /dev/null 2>&1
assert_eq "1 failed" "$? $(shot_of "$tmp/sh-b-static" dashboard-sorted-filtered 1440 interaction)" "b: no sort/filter controls: interaction failed, exit 1"
kill "$SRV_PID" 2>/dev/null

echo "design-shots.cjs: wider labels, navigating buttons, the main form, a hung subresource"
# a-booking style site: nav says "Treatments" and a <button> "Meet the physios"; a
# footer anchor "Our team" (missing page) must lose to the nav button; the book page
# has a 1-field newsletter form first and the 3-field booking form in main
mkdir -p "$fx/a-physio"
NAV_A='<header><nav><a href="treatments.html">Treatments</a> <button type="button" onclick="location.href='"'"'physios.html'"'"'">Meet the physios</button> <a href="book.html">Book a session</a></nav></header>'
FOOT_A='<footer><a href="footer-team.html">Our team</a></footer>'
page "$fx/a-physio/index.html" Physio "$NAV_A<main><h1>Clinic</h1></main>$FOOT_A"
# b-style dashboard whose page holds an image that never finishes loading
mkdir -p "$fx/b-hang"
cp "$fx/b-good/index.html" "$fx/b-hang/index.html"
sed -i '' 's|<main>|<main><img src="/hang.png" alt="">|' "$fx/b-hang/index.html"
page "$fx/a-physio/treatments.html" Treatments "$NAV_A<main><h1>Treatments</h1></main>$FOOT_A"
page "$fx/a-physio/physios.html" Physios "$NAV_A<main><h1>Our physios</h1></main>$FOOT_A"
page "$fx/a-physio/book.html" Book "<header><form id=news><input name=email required><button>Join</button></form></header><main><form id=booking><input name=n required><input name=p required><select name=s required><option value=''>Pick</option><option>Massage</option></select><button>Book</button></form></main>"
# a server that never finishes /hang.png (holds the load event)
cat > "$tmp/hang-server.py" <<'PY'
import http.server, os, sys, time
class H(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/hang"):
            self.send_response(200); self.send_header("Content-Type", "image/png"); self.send_header("Content-Length", "100000"); self.end_headers()
            self.wfile.write(b"\x89PNG"); self.wfile.flush(); time.sleep(600); return
        return super().do_GET()
    def log_message(self, *a): pass
os.chdir(sys.argv[1])
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2])), H).serve_forever()
PY
hp="$(free_port)"
python3 -I "$tmp/hang-server.py" "$fx/b-hang" "$hp" >/dev/null 2>&1 &
HANG_PID=$!
BG_PIDS="$BG_PIDS $HANG_PID"
i=0; until curl -s -o /dev/null "http://127.0.0.1:$hp/index.html" || [ $i -ge 50 ]; do sleep 0.2; i=$((i+1)); done
BENCH_SHOTS_GOTO_MS=2000 BENCH_SHOTS_IDLE_MS=1000 node "$SHOTS" b-dashboard "http://127.0.0.1:$hp/" "$tmp/sh-b-hang" "$NM" > "$tmp/sh-b-hang.log" 2>&1
assert_eq 0 "$?" "a subresource that never loads: design-shots exits 0"
assert_eq "200 200 ok" "$(shot_of "$tmp/sh-b-hang" dashboard 1440 status) $(shot_of "$tmp/sh-b-hang" dashboard 375 status) $(shot_of "$tmp/sh-b-hang" dashboard-sorted-filtered 1440 interaction)" "load timed out but the document answered 200: status kept, page used"
kill "$HANG_PID" 2>/dev/null
serve "$fx/a-physio"
HURL="$SRV_URL"
node "$SHOTS" a-booking "$HURL" "$tmp/sh-a-physio" "$NM" > "$tmp/sh-a-physio.log" 2>&1
assert_eq 0 "$?" "physio site: exits 0"
assert_eq "${HURL}treatments.html" "$(shot_of "$tmp/sh-a-physio" services 1440 url)" "services found by 'Treatments'"
assert_eq "${HURL}physios.html link" "$(shot_of "$tmp/sh-a-physio" team 375 url) $(shot_of "$tmp/sh-a-physio" team 375 found_by)" "team found by the nav button 'Meet the physios' (beats the footer link)"
assert_eq "${HURL}book.html" "$(shot_of "$tmp/sh-a-physio" book 1440 url)" "book found"
assert_eq "booking 3" "$(shot_of "$tmp/sh-a-physio" book-error 1440 submitted_form.id) $(shot_of "$tmp/sh-a-physio" book-error 1440 submitted_form.controls)" "submit-empty uses the main booking form, not the first form"
kill "$SRV_PID" 2>/dev/null
# a document that never answers: one retry, then failed (status null)
cat > "$tmp/dead-server.py" <<'PY'
import socket, sys, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(50)
conns = []
while True:
    c, _ = s.accept(); conns.append(c)
PY
dp="$(free_port)"
python3 -I "$tmp/dead-server.py" "$dp" >/dev/null 2>&1 &
DEAD_PID=$!
BG_PIDS="$BG_PIDS $DEAD_PID"
sleep 0.5
BENCH_SHOTS_GOTO_MS=1500 BENCH_SHOTS_IDLE_MS=500 node "$SHOTS" b-dashboard "http://127.0.0.1:$dp/" "$tmp/sh-b-dead" "$NM" > "$tmp/sh-b-dead.log" 2>&1
assert_eq "1 null" "$? $(shot_of "$tmp/sh-b-dead" dashboard 1440 status)" "no response at all: failed after a retry"
assert_eq yes "$(grep -q 'retry' "$tmp/sh-b-dead.log" && echo yes)" "the retry is logged"
# the overall cap ends a run that would take longer (here: the dead server, cap 2 s)
t0=$(date +%s)
BENCH_SHOTS_TOTAL_MS=2000 node "$SHOTS" c-fix-extend "http://127.0.0.1:$dp/" "$tmp/sh-c-cap" "$NM" > "$tmp/sh-c-cap.log" 2>&1
assert_eq 1 "$?" "overall time cap: exits 1"
assert_eq yes "$([ $(( $(date +%s) - t0 )) -lt 60 ] && echo yes)" "overall time cap: stops early (default per-page waits would take minutes)"
assert_eq "7 yes" "$(mf "$tmp/sh-c-cap" '.shots | length') $(mf "$tmp/sh-c-cap" '[.shots[] | select(.reason // "" | test("time cap"))] | length > 0' | sed 's/true/yes/')" "manifest written with every shot, the untaken ones failed by the cap"
kill "$DEAD_PID" 2>/dev/null

echo "design-json.sh: validation"
DJ="$repo/bench/lib/design-json.sh"
mkjudge() { # file total nitems maxscore
  local items="" i
  for i in $(seq 1 "$3"); do items="$items{\"n\":$i,\"score\":$4,\"why\":\"x\"},"; done
  printf '{"type":"result","result":"```json\\n{\\"items\\":[%s],\\"total\\":%s}\\n```"}' "$(printf '%s' "${items%,}" | sed 's/"/\\"/g')" "$2" > "$1"
}
mkjudge "$tmp/dj1" 70 10 7
assert_eq 70 "$(bash "$DJ" "$tmp/dj1" 2>/dev/null)" "valid judge output gives its total"
mkjudge "$tmp/dj2" 71 10 7
assert_exit 1 bash "$DJ" "$tmp/dj2"
mkjudge "$tmp/dj3" 63 9 7
assert_exit 1 bash "$DJ" "$tmp/dj3"
mkjudge "$tmp/dj4" 110 10 11
assert_exit 1 bash "$DJ" "$tmp/dj4"
echo '{"type":"result","result":"no json here"}' > "$tmp/dj5"
assert_exit 1 bash "$DJ" "$tmp/dj5"
# the last balanced top-level object wins (a draft object before it, braces inside strings)
mkjudge "$tmp/dj6" 70 10 7
/usr/bin/jq '.result = "Draft: {\"total\": 1} then {\"note\":\"a } brace\"} and final:\n" + .result' "$tmp/dj6" > "$tmp/dj6b"
assert_eq 70 "$(bash "$DJ" "$tmp/dj6b" 2>/dev/null)" "design-json: last balanced object, earlier objects ignored"
/usr/bin/jq '.result = .result + "\nAlso {\"x\":1}"' "$tmp/dj6" > "$tmp/dj6c"
assert_exit 1 bash "$DJ" "$tmp/dj6c"

echo "score.sh: blind design judge (fake claude, real shots of c's original site)"
dres="$tmp/design results"
mkdir -p "$dres/plain-claude/c-fix-extend"
cp -R "$repo/bench/tasks/c-fix-extend/." "$dres/plain-claude/c-fix-extend/"
# a site that passes every shot rule (the original site has no kids filter)
rm -rf "$dres/plain-claude/c-fix-extend/site"
cp -R "$fx/c-good" "$dres/plain-claude/c-fix-extend/site"
reset_mark
mkdir -p "$tmp/dtmp"
OUT="$(HOME="$home_without" BENCH_ROOT="$fake" BENCH_SKIP_REVIEW=1 BENCH_SKIP_LIGHTHOUSE=1 BENCH_DESIGN_NODE_MODULES="$NM" \
  FAKE_MODE=design FAKE_MARK="$tmp/mark" TMPDIR="$tmp/dtmp" PATH="$bin:$PATH" /bin/bash "$SCORE" "$dres" 2>&1)"
assert_eq 0 "$?" "score.sh with design judge exits 0"
assert_eq "0 0" "$(cat "$tmp/mark.tmproot.1" 2>/dev/null) $(cat "$tmp/mark.tmproot.2" 2>/dev/null)" "score temp root wiped before every judge call"
assert_eq yes "$(grep -qx -- '--strict-mcp-config' "$tmp/mark.args.1" && echo yes)" "judge call has --strict-mcp-config"
assert_eq yes "$(grep -qF 'shot-01.png, shot-02.png, shot-03.png, shot-04.png, shot-05.png, shot-06.png, shot-07.png' "$tmp/mark.args.1" && echo yes)" "prompt names the actual shot files"
assert_eq 7 "$(grep -c 'shot-[0-9][0-9]\.png' "$dres/_score/plain-claude/c-fix-extend/design-shots-urls.txt" 2>/dev/null | tr -d ' ')" "resolved URL of every shot logged in _score"
assert_eq design_score "$(head -1 "$dres/scores.csv" | awk -F, '{print $NF}')" "design_score is the last column"
assert_eq 75.0 "$(sed -n 2p "$dres/scores.csv" | awk -F, '{print $NF}')" "mean of two judge runs (70, 80)"
assert_eq 2 "$(cat "$tmp/mark.count" 2>/dev/null)" "judge ran twice"
assert_eq "brief.md design-rubric.md shot-01.png shot-02.png shot-03.png shot-04.png shot-05.png shot-06.png shot-07.png" \
  "$(sort "$tmp/mark.ls.1" 2>/dev/null | tr '\n' ' ' | sed 's/ $//')" "judge dir holds only shots, brief and rubric"
assert_eq sealed "$(cat "$tmp/mark.seal.1" 2>/dev/null)" "everything sealed during the design judge"
a1="$(cat "$tmp/mark.args.1")"
assert_eq yes "$(printf '%s\n' "$a1" | grep -qx -- '--model' && printf '%s\n' "$a1" | grep -qx opus && printf '%s\n' "$a1" | grep -qx Read && printf '%s\n' "$a1" | grep -qx -- '--disable-slash-commands' && echo yes)" "judge flags: --model opus, Read only, no slash commands"
assert_eq 0 "$(printf '%s\n' "$a1" | grep -c Bash | tr -d ' ')" "judge gets no Bash"
assert_eq "70 80" "$(/usr/bin/jq -r '[.runs[].total] | join(" ")' "$dres/_score/plain-claude/c-fix-extend/design.json" 2>/dev/null)" "design.json records both runs"
reset_mark
OUT="$(HOME="$home_without" BENCH_ROOT="$fake" BENCH_SKIP_REVIEW=1 BENCH_SKIP_LIGHTHOUSE=1 BENCH_DESIGN_NODE_MODULES="$NM" \
  FAKE_MODE=design FAKE_DESIGN=bad-after-1 FAKE_MARK="$tmp/mark" PATH="$bin:$PATH" /bin/bash "$SCORE" "$dres" 2>&1)"
assert_eq NA "$(sed -n 2p "$dres/scores.csv" | awk -F, '{print $NF}')" "only one valid judge run: NA (never a one-run mean)"
assert_eq yes "$(grep -q 'fewer than 2 valid' "$dres/_score/plain-claude/c-fix-extend/notes.txt" && echo yes)" "reason noted"
assert_eq yes "$([ -f "$dres/_score/plain-claude/c-fix-extend/design-shots/manifest.json" ] && echo yes)" "manifest kept in _score (never given to the judge)"
assert_eq 0 "$(ls "${TMPDIR:-/tmp}" | grep -c '^bench-design' | tr -d ' ')" "design temp dirs removed"
reset_mark
OUT="$(HOME="$home_without" BENCH_ROOT="$fake" BENCH_SKIP_REVIEW=1 BENCH_SKIP_LIGHTHOUSE=1 BENCH_DESIGN_NODE_MODULES="$NM" \
  FAKE_MODE=design FAKE_DESIGN=bad FAKE_MARK="$tmp/mark" PATH="$bin:$PATH" /bin/bash "$SCORE" "$dres" 2>&1)"
assert_eq NA "$(sed -n 2p "$dres/scores.csv" | awk -F, '{print $NF}')" "bad totals: retried once per run, then NA"
assert_eq 4 "$(cat "$tmp/mark.count" 2>/dev/null)" "2 runs x (1 + 1 retry) calls"
assert_eq 755 "$(mode_of "$fake/.git")" "unsealed after the design judge"
# a site whose kids filter does nothing: NA without calling the judge
rm -rf "$dres/plain-claude/c-fix-extend/site"
cp -R "$fx/c-dead-filter" "$dres/plain-claude/c-fix-extend/site"
reset_mark
OUT="$(HOME="$home_without" BENCH_ROOT="$fake" BENCH_SKIP_REVIEW=1 BENCH_SKIP_LIGHTHOUSE=1 BENCH_DESIGN_NODE_MODULES="$NM" \
  FAKE_MODE=design FAKE_MARK="$tmp/mark" PATH="$bin:$PATH" /bin/bash "$SCORE" "$dres" 2>&1)"
assert_eq "NA none" "$(sed -n 2p "$dres/scores.csv" | awk -F, '{print $NF}') $(cat "$tmp/mark.count" 2>/dev/null || echo none)" "failed interaction: design_score NA, judge not called"
assert_eq yes "$(grep -q 'events-kids@1440.*interaction failed' "$dres/_score/plain-claude/c-fix-extend/notes.txt" && echo yes)" "failed shot named in notes"
# no site at all: NA without calling the judge
rm -rf "$dres/plain-claude/c-fix-extend/site"
reset_mark
OUT="$(HOME="$home_without" BENCH_ROOT="$fake" BENCH_SKIP_REVIEW=1 BENCH_SKIP_LIGHTHOUSE=1 BENCH_DESIGN_NODE_MODULES="$NM" \
  FAKE_MODE=design FAKE_MARK="$tmp/mark" PATH="$bin:$PATH" /bin/bash "$SCORE" "$dres" 2>&1)"
assert_eq "NA none" "$(sed -n 2p "$dres/scores.csv" | awk -F, '{print $NF}') $(cat "$tmp/mark.count" 2>/dev/null || echo none)" "site did not start: design_score NA, judge not called"
assert_eq yes "$(grep -q 'site did not start: design_score NA' "$dres/_score/plain-claude/c-fix-extend/notes.txt" && echo yes)" "reason noted"
cp -R "$fx/c-good" "$dres/plain-claude/c-fix-extend/site"

echo "design-gate.sh: complete, clean shot sets only"
DG="$repo/bench/lib/design-gate.sh"
gd="$tmp/gate"
mkgate() { # n-shots rc [jq edit]
  rm -rf "$gd"; mkdir -p "$gd"
  local i shots=""
  for i in $(seq 1 "$1"); do f="shot-$(printf '%02d' "$i").png"; : > "$gd/$f"; shots="$shots{\"file\":\"$f\",\"page\":\"p$i\",\"width\":1440,\"url\":\"u\",\"status\":200,\"found_by\":\"link\",\"ok\":true},"; done
  echo "{\"shots\":[${shots%,}]}" | /usr/bin/jq "${3:-.}" > "$gd/manifest.json"
  echo "$2" > "$gd/exit-code"
}
mkgate 7 0
assert_eq "" "$(bash "$DG" c-fix-extend "$gd")" "7 clean shots, exit 0: no reason (scored)"
mkgate 6 0
assert_eq yes "$(bash "$DG" c-fix-extend "$gd" | grep -q 'expected 7' && echo yes)" "6 of 7 shots: NA"
mkgate 7 1
assert_eq yes "$(bash "$DG" c-fix-extend "$gd" | grep -q 'exited 1' && echo yes)" "design-shots exit 1: NA"
mkgate 3 0
assert_eq "" "$(bash "$DG" b-dashboard "$gd")" "b: 3 shots ok"
mkgate 9 0 '.shots[2].ok = false | .shots[2].status = 500 | .shots[2].reason = "HTTP 500"'
assert_eq yes "$(bash "$DG" a-booking "$gd" | grep -q 'p3@1440.*HTTP 500' && echo yes)" "a failed shot in the manifest: NA with the reason"
mkgate 9 0
rm "$gd/exit-code"
assert_eq yes "$(bash "$DG" a-booking "$gd" | grep -q 'did not run' && echo yes)" "no exit code recorded: NA"

echo "score.sh: TERM during the design judge restores everything"
reset_mark
mkdir -p "$tmp/design tmp"
HOME="$home_without" BENCH_ROOT="$fake" BENCH_SKIP_REVIEW=1 BENCH_SKIP_LIGHTHOUSE=1 BENCH_DESIGN_NODE_MODULES="$NM" \
  FAKE_MODE=sleep FAKE_MARK="$tmp/mark" TMPDIR="$tmp/design tmp" PATH="$bin:$PATH" /bin/bash "$SCORE" "$dres" > "$tmp/design-term.out" 2>&1 &
spid=$!
BG_PIDS="$BG_PIDS $spid"
i=0; until [ -e "$tmp/mark.started" ] || [ $i -ge 300 ]; do sleep 0.2; i=$((i+1)); done
assert_eq sealed "$(cat "$tmp/mark.seal.1" 2>/dev/null)" "sealed during the design judge call"
kill -TERM "$spid"
wait "$spid"
assert_eq 143 "$?" "score.sh exits 143 on TERM during the design judge"
assert_eq "755 700 755 700" "$(mode_of "$fake/.git") $(mode_of "$fake/.superpowers") $(mode_of "$fake/bench/results") $(mode_of "$home_without/.product-team-runs/bench-private")" "modes restored after TERM in the design judge"
assert_eq 755 "$(mode_of "$dres/_score")" "score folder mode restored"
assert_eq 0 "$(ls "$tmp/design tmp" | grep -c 'bench-' | tr -d ' ')" "design temp dirs removed after TERM"
assert_eq dead "$(kill -0 "$(cat "$tmp/mark.pid" 2>/dev/null)" 2>/dev/null && echo alive || echo dead)" "design judge process killed"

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
assert_eq "superpowers-only,c-fix-extend,0,28,NA,NA,NA,NA,NA,NA,NA" "$(row superpowers-only c-fix-extend)" "copy failure: row with the real hidden_total"
assert_eq "" "$(git -C "$repo" status --porcelain -- bench/judge)" "judge folder untouched"
assert_eq no "$([ -e "$repo/bench/judge/test-results" ] || [ -e "$repo/bench/judge/last-run.json" ] && echo yes || echo no)" "no Playwright output inside the judge"
assert_eq 0 "$(cd "$repo" && shasum -a 256 -c bench/judge.sha256 >/dev/null 2>&1; echo $?)" "real judge still verifies"

finish_tests
