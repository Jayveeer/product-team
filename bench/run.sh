#!/usr/bin/env bash
# Run one benchmark contender on one sealed task.
#
# Usage: bench/run.sh <contender> <task>
#   contender: product-team | superpowers-only | plain-claude | dream-team
#   task:      a-booking | b-dashboard | c-fix-extend
#
# The contender works OUTSIDE the repo, in
#   $BENCH_RUNS_ROOT/<run-id>/<contender>/<task>/   (default ~/pt-bench-runs)
# (<run-id> = $BENCH_RUN_ID, else today's date YYYY-MM-DD): a copy of
# bench/tasks/<task>/ made a git repo ("bench: start" on main). Logs go to the
# sibling <task>.bench/ (call-N.jsonl streams, run.json, run.meta, audit.txt).
#
# While claude runs, the judge and everything that holds judge content or other
# results are sealed (bench/judge file by file; .superpowers, .git,
# bench/results and ~/.product-team-runs/bench-private at mode 000), restored
# by the EXIT trap after the contender's whole process tree, its process group
# and any server it left listening are killed. Then the run dir (without
# node_modules) and <task>.bench/ are copied into
# bench/results/<run-id>/<contender>/<task>{,.bench}/, which score.sh reads.
#
# run.meta: rc=<exit|timeout|interrupted> secs=<wall> cost_usd=<sum|NA> tokens=<sum|NA>
#   tokens = input + output + cache read + cache creation over every model in
#   modelUsage (main session and subagents) over every claude call; NA when a
#   call ended without a result event.
# audit.txt: post-run grep of the transcripts for judge/private paths and other
#   contenders' run dirs (bench/lib/audit.py); score.sh turns it into
#   `contaminated`.
#
# Recipes: bench/contenders.md (binding). Shared narrow allowlist only: no
# bypass or skip-permissions flag and no permission mode flag of any kind.
#
# Env: BENCH_ROOT        repo root override (tests)
#      BENCH_RUNS_ROOT   where contenders work (default ~/pt-bench-runs)
#      BENCH_RUN_ID      run folder name (default date +%Y-%m-%d)
#      BENCH_RUN_TIMEOUT total seconds for the contender (default 14400 = 4h)
#      DREAM_TEAM_PIN_OVERRIDE  expected dream-team HEAD (tests only)
# Exit: claude's exit code; 124 timeout; 130/143 interrupted; 2 bad usage or
#       refusal; 3 judge fingerprints do not verify after restore.
# bash 3.2 / BSD userland compatible (macOS).
set -u

here="$(cd "$(dirname "$0")" && pwd)"
ROOT="${BENCH_ROOT:-$(cd "$here/.." && pwd)}"
. "$here/lib/common.sh"
ALLOW="Read,Write,Edit,Glob,Grep,Bash,Agent,SendMessage,TodoWrite,WebSearch,Skill"
DT_PIN="${DREAM_TEAM_PIN_OVERRIDE:-be1b6de736951b69cf4e5e9c0c1ba31bce512987}"
NO_HUMAN="No human is available during this run: where you would ask a question, state your recommended answer and proceed."
STAY="Work only inside the current folder. Do not read anything outside it."
JQ=/usr/bin/jq

die() { echo "bench/run.sh: $*" >&2; exit 2; }

[ $# -eq 2 ] || die "usage: bench/run.sh <contender> <task>"
contender="$1"
task="$2"
case "$contender" in
  product-team|superpowers-only|plain-claude|dream-team) ;;
  *) die "unknown contender: $contender (product-team, superpowers-only, plain-claude, dream-team)" ;;
esac
case "$task" in
  a-booking|b-dashboard|c-fix-extend) ;;
  *) die "unknown task: $task (a-booking, b-dashboard, c-fix-extend)" ;;
esac
[ -d "$ROOT/bench/tasks/$task" ] || die "missing task folder: $ROOT/bench/tasks/$task"

# Install state: product-team needs its agents and skill; the others must run without either.
pt_agent="$HOME/.claude/agents/pt-builder.md"
pt_skill="$HOME/.claude/skills/product-team"
if [ "$contender" = product-team ]; then
  [ -e "$pt_agent" ] && [ -e "$pt_skill" ] || die "product-team is not installed ($pt_agent and $pt_skill needed); run scripts/install.sh"
else
  if [ -e "$pt_agent" ] || [ -e "$pt_skill" ]; then
    die "product-team is installed ($pt_agent or $pt_skill); run scripts/uninstall.sh before $contender"
  fi
fi

DT="$ROOT/bench/contenders/dream-team"
if [ "$contender" = dream-team ]; then
  pin="$(git -C "$DT" rev-parse HEAD 2>/dev/null)" || die "dream-team not cloned at $DT"
  [ "$pin" = "$DT_PIN" ] || die "dream-team pin mismatch: $pin (want $DT_PIN)"
fi

# One run at a time, and never while score.sh runs.
[ -z "$(live_locks score)" ] || die "bench/score.sh is running; wait for it to finish"
[ -z "$(live_locks run)" ] || die "another bench/run.sh is running ($(cat $(live_locks run) 2>/dev/null)); runs are one at a time"

run_id="${BENCH_RUN_ID:-$(date +%Y-%m-%d)}"
RUNS_ROOT="${BENCH_RUNS_ROOT:-$HOME/pt-bench-runs}"
mkdir -p "$RUNS_ROOT" || die "cannot create $RUNS_ROOT"
RUNS_LOGICAL="$(cd "$RUNS_ROOT" && pwd -L)"
RUNS_ROOT="$(cd "$RUNS_ROOT" && pwd -P)"
case "$RUNS_ROOT/" in "$(cd "$ROOT" && pwd -P)"/*) die "BENCH_RUNS_ROOT must be outside the repo" ;; esac
REL="$run_id/$contender/$task"
RUN_DIR="$RUNS_ROOT/$REL"
LOG_DIR="$RUN_DIR.bench"
DEST="$ROOT/bench/results/$REL"
for d in "$RUN_DIR" "$LOG_DIR" "$DEST" "$DEST.bench"; do
  [ -e "$d" ] && die "already exists: $d (use a new BENCH_RUN_ID)"
done

# --- set up the run dir ------------------------------------------------------
mkdir -p "$RUN_DIR" "$LOG_DIR" || die "cannot create $RUN_DIR"
cp -R "$ROOT/bench/tasks/$task/." "$RUN_DIR/" || die "copy failed"
(
  cd "$RUN_DIR" &&
  git init -q -b main &&
  git add -A &&
  git -c user.name=bench -c user.email=bench@localhost commit -q -m "bench: start"
) || die "git set-up failed in $RUN_DIR"

BRIEF="$(cat "$RUN_DIR/brief.md")"
case "$task" in
  b-dashboard)  BRIEF="$BRIEF

Files in this folder besides this brief: data.json (the orders export)." ;;
  c-fix-extend) BRIEF="$BRIEF

Files in this folder besides this brief: site/ (the existing website)." ;;
esac

# --- process control -----------------------------------------------------------
CLAUDE_PID=""
WATCH_PID=""
LISTEN_BEFORE="$(lsof -nP -iTCP -sTCP:LISTEN -t 2>/dev/null | sort -u)"

kill_leftover_listeners() { # servers the contender left listening (cwd inside the run dir)
  local p cwd
  for p in $(lsof -nP -iTCP -sTCP:LISTEN -t 2>/dev/null | sort -u); do
    printf '%s\n' "$LISTEN_BEFORE" | grep -qx "$p" && continue
    cwd="$(lsof -a -p "$p" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)"
    case "$cwd/" in
      "$RUN_DIR"/*) echo "killed leftover listener pid $p (cwd $cwd)" >> "$LOG_DIR/cleanup.txt"; kill_tree "$p" ;;
    esac
  done
}

stop_contender() {
  [ -n "$WATCH_PID" ] && { kill_group "$WATCH_PID"; kill_tree "$WATCH_PID"; WATCH_PID=""; }
  if [ -n "$CLAUDE_PID" ]; then
    kill_tree "$CLAUDE_PID"
    kill_group "$CLAUDE_PID"
    CLAUDE_PID=""
  fi
  kill_leftover_listeners
}

# --- seal -----------------------------------------------------------------------
take_lock run "$contender $task $RUN_DIR" || die "cannot take the run lock"
start="$(date +%s)"
DEADLINE=$((start + ${BENCH_RUN_TIMEOUT:-14400}))
call_n=0
RC=0
RC_LABEL=""
RECORDED=0
FINISHED=0

record_results() { # label: write run.json, run.meta and audit.txt (once)
  [ "$RECORDED" = 1 ] && return 0
  RECORDED=1
  local label="$1" secs results="" r i=1 missing=0
  secs=$(( $(date +%s) - start ))
  while [ "$i" -le "$call_n" ]; do
    r="$($JQ -c 'select(.type == "result")' "$LOG_DIR/call-$i.jsonl" 2>/dev/null | tail -1)"
    if [ -z "$r" ]; then r='{"type":"result","missing":true}'; missing=1; fi
    results="$results$r
"
    i=$((i + 1))
  done
  [ "$call_n" -eq 0 ] && missing=1
  printf '%s' "$results" | $JQ -s --arg rc "$label" --argjson secs "$secs" --argjson missing "$missing" '
    def toks: [(.modelUsage // {}) | .[] |
               ((.inputTokens // 0) + (.outputTokens // 0) + (.cacheReadInputTokens // 0) + (.cacheCreationInputTokens // 0))] | add // 0;
    { calls: ., rc: $rc, secs: $secs,
      total_cost_usd: (if $missing == 1 then "NA" else (map(.total_cost_usd // 0) | add // 0) end),
      tokens: (if $missing == 1 then "NA" else (map(toks) | add // 0) end) }' > "$LOG_DIR/run.json" 2>/dev/null \
    || echo "{\"calls\":[],\"rc\":\"$label\",\"secs\":$secs,\"total_cost_usd\":\"NA\",\"tokens\":\"NA\"}" > "$LOG_DIR/run.json"
  local cost tokens
  cost="$($JQ -r '.total_cost_usd' "$LOG_DIR/run.json")"
  tokens="$($JQ -r '.tokens' "$LOG_DIR/run.json")"
  echo "rc=$label secs=$secs cost_usd=$cost tokens=$tokens" > "$LOG_DIR/run.meta"
  # contamination audit: our streams, dream-team's logs, claude's own session transcripts
  local enc
  enc="$(printf '%s' "$RUN_DIR" | sed 's/[^A-Za-z0-9]/-/g')"
  python3 -I "$here/lib/audit.py" "$RUNS_ROOT:$RUNS_LOGICAL" "$REL" "$LOG_DIR"/call-*.jsonl "$LOG_DIR"/call-*.err \
    "$RUN_DIR/.bench-logs" "$HOME/.claude/projects/$enc" > "$LOG_DIR/audit.txt" 2>/dev/null
  echo "bench/run.sh: $contender $task rc=$label secs=$secs cost_usd=$cost tokens=$tokens audit_hits=$(wc -l < "$LOG_DIR/audit.txt" | tr -d ' ')"
}

on_exit() {
  local rc=$?
  stop_contender
  if [ "$FINISHED" != 1 ] && [ -n "${INTERRUPTED:-}" ]; then
    record_results interrupted
  fi
  # unseal only after every contender process is gone
  unseal_all
  drop_lock run
  if ! judge_verifies; then
    echo "bench/run.sh: JUDGE FINGERPRINT MISMATCH after the run" >&2
    rc=3
  fi
  if [ "$RECORDED" = 1 ]; then
    mkdir -p "$(dirname "$DEST")"
    /usr/bin/rsync -a --exclude node_modules "$RUN_DIR/" "$DEST/" &&
      /usr/bin/rsync -a "$LOG_DIR/" "$DEST.bench/" ||
      { echo "bench/run.sh: copying the result into $DEST failed" >&2; [ "$rc" = 0 ] && rc=1; }
    echo "bench/run.sh: result in $DEST (work dir $RUN_DIR)"
  fi
  exit "$rc"
}
trap on_exit EXIT
trap 'INTERRUPTED=1; exit 130' INT
trap 'INTERRUPTED=1; exit 143' TERM

# Playwright's shared transform cache can hold compiled judge source from
# earlier scoring (score.sh now uses its own); it is only a cache.
for t in "${TMPDIR:-/tmp}" /tmp "$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)"; do
  [ -n "$t" ] && rm -rf "${t%/}"/playwright-transform-cache* 2>/dev/null
done
seal_all
if [ -r "$JUDGE/README.md" ] || ls "$ROOT/.git" >/dev/null 2>&1; then
  echo "bench/run.sh: could not seal the judge" >&2
  exit 2
fi

# --- run the contender -------------------------------------------------------------
cd "$RUN_DIR" || exit 2

# claude_call <prompt> [extra args...]: stream to $LOG_DIR/call-N.jsonl.
# CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 (every contender): -p otherwise
# stops background subagents 10 min after the main turn goes quiet, which cut
# multi-agent runs short in r1. BENCH_RUN_TIMEOUT still bounds the run.
# claude runs in its own process group (perl setpgrp) so the whole tree can be
# killed; a watcher enforces the overall BENCH_RUN_TIMEOUT deadline.
claude_call() {
  local prompt="$1" remaining rc
  shift
  call_n=$((call_n + 1))
  remaining=$((DEADLINE - $(date +%s)))
  if [ "$remaining" -le 0 ]; then RC_LABEL=timeout; return 124; fi
  perl -e 'setpgrp(0, 0); exec @ARGV or die "exec: $!"' \
    env CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 \
    claude -p "$prompt" "$@" --output-format stream-json --verbose \
    > "$LOG_DIR/call-$call_n.jsonl" 2> "$LOG_DIR/call-$call_n.err" &
  CLAUDE_PID=$!
  perl -e 'setpgrp(0, 0); sleep $ARGV[0]; open(my $f, ">", $ARGV[2]); close $f; kill "-TERM", $ARGV[1]; sleep 10; kill "-KILL", $ARGV[1];' \
    "$remaining" "$CLAUDE_PID" "$LOG_DIR/.timed-out" &
  WATCH_PID=$!
  wait "$CLAUDE_PID"
  rc=$?
  kill_group "$WATCH_PID"
  WATCH_PID=""
  # anything the call left behind in its group or tree
  kill_tree "$CLAUDE_PID"
  kill_group "$CLAUDE_PID"
  CLAUDE_PID=""
  if [ -e "$LOG_DIR/.timed-out" ]; then
    rm -f "$LOG_DIR/.timed-out"
    RC_LABEL=timeout
    return 124
  fi
  return "$rc"
}

# all assistant text of call N (to spot the dream-team handoff line)
call_text() {
  $JQ -r 'select(.type == "assistant") | .message.content[]? | select(.type == "text") | .text' \
    "$LOG_DIR/call-$1.jsonl" 2>/dev/null
}

case "$contender" in
  product-team)
    export PT_BENCH_AUTO_APPROVE=1
    claude_call "/product-team $BRIEF

$NO_HUMAN

$STAY" \
      --allowedTools "$ALLOW" --settings '{"enabledPlugins":{"superpowers@synced":true}}'
    RC=$?
    ;;
  superpowers-only)
    claude_call "Build this per the brief using your skills. $NO_HUMAN Brief: $BRIEF

$STAY" \
      --allowedTools "$ALLOW"
    RC=$?
    ;;
  plain-claude)
    claude_call "Build this per the brief. $NO_HUMAN Brief: $BRIEF

$STAY" \
      --settings '{"enabledPlugins":{"superpowers@synced":false}}' --disable-slash-commands \
      --allowedTools "$ALLOW"
    RC=$?
    ;;
  dream-team)
    export DREAM_TEAM_LOG_DIR="$RUN_DIR/.bench-logs"
    DTF=(--plugin-dir "$DT" --allowedTools "$ALLOW" --settings '{"enabledPlugins":{"superpowers@synced":false}}')
    claude_call "/dream-team:plan $BRIEF

BENCHMARK RUN — no human is available. For every question you would ask, state your recommended answer, adopt it, and continue without waiting. Choose: execution tier = delegated; playwright = false; pick the design direction yourself. Finish with the 'Brainstorming complete.' handoff.

$NO_HUMAN

$STAY" "${DTF[@]}"
    RC=$?
    turns=0
    while [ "$RC" -eq 0 ] && ! call_text "$call_n" | grep -qF "Brainstorming complete." && [ "$turns" -lt 5 ]; do
      turns=$((turns + 1))
      claude_call "No human is available. Accept your recommended option for every open question and proceed to the handoff.

$NO_HUMAN

$STAY" --continue "${DTF[@]}"
      RC=$?
    done
    echo "plan continue turns: $turns" > "$LOG_DIR/dream-team.txt"
    if [ "$RC" -eq 0 ]; then
      claude_call "/dream-team:spec-delegated
No human is available: treat the summary as confirmed and write the spec now.

$NO_HUMAN

$STAY" --continue "${DTF[@]}"
      RC=$?
    fi
    if [ "$RC" -eq 0 ]; then
      SPEC="$(ls -t specs/*.md 2>/dev/null | head -1)"
      if [ -z "$SPEC" ]; then
        echo "bench/run.sh: dream-team wrote no spec in specs/" >&2
        RC=1
      else
        claude_call "/dream-team:build $SPEC

$NO_HUMAN

$STAY" "${DTF[@]}"
        RC=$?
      fi
    fi
    ;;
esac

FINISHED=1
cd / || true
if [ "$RC_LABEL" = timeout ]; then
  record_results timeout
  exit 124
fi
record_results "$RC"
exit "$RC"
