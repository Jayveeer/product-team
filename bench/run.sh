#!/usr/bin/env bash
# Run one benchmark contender on one sealed task.
#
# Usage: bench/run.sh <contender> <task>
#        bench/run.sh --resume <contender> <task>
#   contender: product-team | superpowers-only | plain-claude | dream-team
#   task:      a-booking | b-dashboard | c-fix-extend
#
# --resume carries a run across a usage-limit reset or a service error (any
# cut-off run; the prompt is the same neutral one for every contender): it
# reuses the existing
# run dir and <task>.bench (refuses if either is missing), waits until the
# limit's reset time + $BENCH_RESET_MARGIN (default 90 s) if that is still
# ahead, seals exactly as a normal run, finds the session id in the newest
# call-N.jsonl that has one, and runs (from the same cwd, so the session store
# matches) claude -p --resume <sid> "<RESUME_PROMPT>" with that contender's
# recipe flags and env. dream-team resumes whichever recipe call was cut off
# (plan, plan-continue, spec or build; from .bench/calls.tsv, or inferred for
# runs made before calls.tsv existed) and then runs the remaining steps. New
# calls append call-N+1...; the earlier copy-back in bench/results is moved
# aside to <task>{,.bench}.pre-resume-<epoch> and a fresh copy-back is made at
# the end. run.meta secs = active time over all invocations (waits excluded),
# cost/tokens per lib/usage.sh (per session, the last result of the session's
# last call - result events are cumulative per session - summed over sessions),
# resumes=<k>. BENCH_RUN_TIMEOUT counts
# active time only.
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
# run.meta: rc=<exit|timeout|interrupted> secs=<active> cost_usd=<sum|NA> tokens=<sum|NA> resumes=<k>
# calls.tsv: one line per call: N<TAB>step<TAB>new|resume<TAB>rc<TAB>secs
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
#      BENCH_RESET_MARGIN seconds to wait past a limit reset (default 90)
#      BENCH_FAKE_NOW    fixed "now" for the reset wait (tests only)
# Exit: claude's exit code; 124 timeout; 130/143 interrupted; 2 bad usage or
#       refusal; 3 judge fingerprints do not verify after restore.
# bash 3.2 / BSD userland compatible (macOS).
set -u

here="$(cd "$(dirname "$0")" && pwd)"
ROOT="${BENCH_ROOT:-$(cd "$here/.." && pwd)}"
. "$here/lib/common.sh"
. "$here/lib/limit.sh"
. "$here/lib/usage.sh"
ALLOW="Read,Write,Edit,Glob,Grep,Bash,Agent,SendMessage,TodoWrite,WebSearch,Skill"
DT_PIN="${DREAM_TEAM_PIN_OVERRIDE:-be1b6de736951b69cf4e5e9c0c1ba31bce512987}"
NO_HUMAN="No human is available during this run: where you would ask a question, state your recommended answer and proceed."
STAY="Work only inside the current folder. Do not read anything outside it."
RESUME_PROMPT="Your previous session was interrupted (usage limit or a service error). Any background agents you had running were stopped. Continue the job from exactly where you stopped: check what is already done in this folder, redo any step whose agent was stopped, and finish the job. $NO_HUMAN $STAY"
JQ=/usr/bin/jq

die() { echo "bench/run.sh: $*" >&2; exit 2; }

RESUME=0
if [ "${1:-}" = --resume ]; then RESUME=1; shift; fi
[ $# -eq 2 ] || die "usage: bench/run.sh [--resume] <contender> <task>"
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
PREV_SECS=0
RESUMES=0
PREV_N=0
SID=""
CUT=""
meta_get() { tr ' ' '\n' < "$LOG_DIR/run.meta" 2>/dev/null | sed -n "s/^$1=//p" | head -1; }

if [ "$RESUME" = 0 ]; then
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
else
  # --- resume: reuse the run dir and its logs ------------------------------------
  [ -d "$RUN_DIR" ] || die "nothing to resume: run dir $RUN_DIR is missing"
  [ -d "$LOG_DIR" ] || die "nothing to resume: $LOG_DIR is missing"
  PREV_N="$(last_call_n "$LOG_DIR")"
  [ "$PREV_N" -gt 0 ] || die "nothing to resume: no call-N.jsonl in $LOG_DIR"
  i="$PREV_N"
  while [ "$i" -ge 1 ] && [ -z "$SID" ]; do
    SID="$($JQ -r 'select(.session_id != null) | .session_id' "$LOG_DIR/call-$i.jsonl" 2>/dev/null | tail -1)"
    i=$((i - 1))
  done
  [ -n "$SID" ] || die "nothing to resume: no session_id in $LOG_DIR/call-*.jsonl"
  s="$(meta_get secs)"; case "$s" in ''|*[!0-9]*) ;; *) PREV_SECS="$s" ;; esac
  s="$(meta_get resumes)"; case "$s" in ''|*[!0-9]*) ;; *) RESUMES="$s" ;; esac
  RESUMES=$((RESUMES + 1))
  # calls.tsv backfill for runs made before it existed (labels from the recipe)
  if [ ! -s "$LOG_DIR/calls.tsv" ]; then
    T="$(sed -n 's/^plan continue turns: //p' "$LOG_DIR/dream-team.txt" 2>/dev/null)"
    case "$T" in ''|*[!0-9]*) T=$((PREV_N - 1)) ;; esac
    i=1
    while [ "$i" -le "$PREV_N" ]; do
      if [ "$contender" != dream-team ]; then st=main
      elif [ "$i" -eq 1 ]; then st=plan
      elif [ "$i" -le $((1 + T)) ]; then st=plan-continue
      elif [ "$i" -eq $((2 + T)) ]; then st=spec
      else st=build; fi
      printf '%s\t%s\t%s\t%s\t%s\n' "$i" "$st" new "?" "?" >> "$LOG_DIR/calls.tsv"
      i=$((i + 1))
    done
  fi
  CUT="$(tail -1 "$LOG_DIR/calls.tsv" | cut -f2)"
  [ -n "$CUT" ] || die "cannot tell which call was cut off ($LOG_DIR/calls.tsv)"
  echo "bench/run.sh: resuming $contender $task at step $CUT (session $SID, resume $RESUMES)"
  # wait for the limit to reset (not counted as active time)
  if limit_hit "$LOG_DIR"; then
    target=$(( $(limit_reset_epoch "$LOG_DIR") + ${BENCH_RESET_MARGIN:-90} ))
    while [ "$(bench_now)" -lt "$target" ]; do
      left=$((target - $(bench_now)))
      [ "$left" -gt 60 ] && left=60
      echo "bench/run.sh: usage limit; waiting until $(date -r "$target" '+%F %T') to resume"
      sleep "$left"
    done
  fi
fi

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
DEADLINE=$((start + ${BENCH_RUN_TIMEOUT:-14400} - PREV_SECS))
call_n="$PREV_N"
STEP=main
KIND=new
RC=0
RC_LABEL=""
RECORDED=0
FINISHED=0

record_results() { # label: write run.json, run.meta and audit.txt (once)
  [ "$RECORDED" = 1 ] && return 0
  RECORDED=1
  local label="$1" secs results="" r i=1
  secs=$(( PREV_SECS + $(date +%s) - start ))
  while [ "$i" -le "$call_n" ]; do
    r="$($JQ -R -c 'fromjson? | objects | select(.type == "result")' "$LOG_DIR/call-$i.jsonl" 2>/dev/null | tail -1)"
    [ -n "$r" ] || r='{"type":"result","missing":true}'
    results="$results$r
"
    i=$((i + 1))
  done
  local cost tokens
  # result events are cumulative per session (a --resume or a --continue that
  # keeps the id reports the whole session so far): see lib/usage.sh
  set -- $(usage_totals "$LOG_DIR" "$call_n")
  cost="${1:-NA}" tokens="${2:-NA}"
  [ "$call_n" -eq 0 ] && cost=NA tokens=NA
  printf '%s' "$results" | $JQ -s --arg rc "$label" --argjson secs "$secs" --arg cost "$cost" --arg tokens "$tokens" '
    { calls: ., rc: $rc, secs: $secs,
      total_cost_usd: ($cost | tonumber? // $cost), tokens: ($tokens | tonumber? // $tokens) }' > "$LOG_DIR/run.json" 2>/dev/null \
    || echo "{\"calls\":[],\"rc\":\"$label\",\"secs\":$secs,\"total_cost_usd\":\"$cost\",\"tokens\":\"$tokens\"}" > "$LOG_DIR/run.json"
  echo "rc=$label secs=$secs cost_usd=$cost tokens=$tokens resumes=$RESUMES" > "$LOG_DIR/run.meta"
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
if [ "$RESUME" = 1 ]; then
  # the earlier copy-back is kept aside; a fresh one is made at the end
  ts="$(date +%s)"
  [ -e "$DEST" ] && mv "$DEST" "$DEST.pre-resume-$ts"
  [ -e "$DEST.bench" ] && mv "$DEST.bench" "$DEST.bench.pre-resume-$ts"
fi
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
# API_TIMEOUT_MS=1800000 (every contender): the 600 s default killed two
# overnight runs with "Request timed out".
# claude runs in its own process group (perl setpgrp) so the whole tree can be
# killed; a watcher enforces the overall BENCH_RUN_TIMEOUT deadline.
claude_call() { # prompt [flags...]
  local prompt="$1"
  shift
  claude_exec "$prompt" "$@"
}
claude_exec() { # args after `claude -p`; logs N, $STEP, $KIND, rc, secs to calls.tsv
  local remaining rc t0
  t0="$(date +%s)"
  remaining=$((DEADLINE - t0))
  if [ "$remaining" -le 0 ]; then RC_LABEL=timeout; return 124; fi
  # numbered only once it will really run, so a spent budget leaves no hole
  call_n=$((call_n + 1))
  perl -e 'setpgrp(0, 0); exec @ARGV or die "exec: $!"' \
    env CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0 API_TIMEOUT_MS=1800000 \
    claude -p "$@" --output-format stream-json --verbose \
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
    rc=124
  fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$call_n" "$STEP" "$KIND" "$rc" "$(( $(date +%s) - t0 ))" >> "$LOG_DIR/calls.tsv"
  return "$rc"
}

# all assistant text of call N (to spot the dream-team handoff line)
call_text() {
  $JQ -r 'select(.type == "assistant") | .message.content[]? | select(.type == "text") | .text' \
    "$LOG_DIR/call-$1.jsonl" 2>/dev/null
}

# recipe flags and env per contender (bench/contenders.md)
case "$contender" in
  product-team)
    export PT_BENCH_AUTO_APPROVE=1
    FLAGS=(--allowedTools "$ALLOW" --settings '{"enabledPlugins":{"superpowers@synced":true}}') ;;
  superpowers-only)
    FLAGS=(--allowedTools "$ALLOW") ;;
  plain-claude)
    FLAGS=(--settings '{"enabledPlugins":{"superpowers@synced":false}}' --disable-slash-commands --allowedTools "$ALLOW") ;;
  dream-team)
    export DREAM_TEAM_LOG_DIR="$RUN_DIR/.bench-logs"
    FLAGS=(--plugin-dir "$DT" --allowedTools "$ALLOW" --settings '{"enabledPlugins":{"superpowers@synced":false}}') ;;
esac

# dream-team recipe steps, from a given point (used by a fresh run and a resume)
dt_turns_used() { awk -F'\t' '$2 == "plan-continue" && $3 == "new"' "$LOG_DIR/calls.tsv" 2>/dev/null | wc -l | tr -d ' '; }
dt_plan_loop() { # keep the plan conversation going until the handoff (cap 5 turns)
  local turns
  turns="$(dt_turns_used)"
  while [ "$RC" -eq 0 ] && ! call_text "$call_n" | grep -qF "Brainstorming complete." && [ "$turns" -lt 5 ]; do
    turns=$((turns + 1))
    STEP=plan-continue KIND=new
    claude_call "No human is available. Accept your recommended option for every open question and proceed to the handoff.

$NO_HUMAN

$STAY" --continue "${FLAGS[@]}"
    RC=$?
  done
  echo "plan continue turns: $turns" > "$LOG_DIR/dream-team.txt"
}
dt_spec() {
  [ "$RC" -eq 0 ] || return 0
  STEP=spec KIND=new
  claude_call "/dream-team:spec-delegated
No human is available: treat the summary as confirmed and write the spec now.

$NO_HUMAN

$STAY" --continue "${FLAGS[@]}"
  RC=$?
}
dt_build() {
  [ "$RC" -eq 0 ] || return 0
  SPEC="$(ls -t specs/*.md 2>/dev/null | head -1)"
  if [ -z "$SPEC" ]; then
    echo "bench/run.sh: dream-team wrote no spec in specs/" >&2
    RC=1
    return 0
  fi
  STEP=build KIND=new
  claude_call "/dream-team:build $SPEC

$NO_HUMAN

$STAY" "${FLAGS[@]}"
  RC=$?
}

if [ "$RESUME" = 1 ]; then
  STEP="$CUT" KIND=resume
  claude_exec --resume "$SID" "$RESUME_PROMPT" "${FLAGS[@]}"
  RC=$?
  if [ "$contender" = dream-team ]; then
    case "$CUT" in
      plan|plan-continue) dt_plan_loop; dt_spec; dt_build ;;
      spec) dt_build ;;
    esac
  fi
else
  case "$contender" in
    product-team)
      claude_call "/product-team $BRIEF

$NO_HUMAN

$STAY" "${FLAGS[@]}"
      RC=$?
      ;;
    superpowers-only)
      claude_call "Build this per the brief using your skills. $NO_HUMAN Brief: $BRIEF

$STAY" "${FLAGS[@]}"
      RC=$?
      ;;
    plain-claude)
      claude_call "Build this per the brief. $NO_HUMAN Brief: $BRIEF

$STAY" "${FLAGS[@]}"
      RC=$?
      ;;
    dream-team)
      STEP=plan
      claude_call "/dream-team:plan $BRIEF

BENCHMARK RUN — no human is available. For every question you would ask, state your recommended answer, adopt it, and continue without waiting. Choose: execution tier = delegated; playwright = false; pick the design direction yourself. Finish with the 'Brainstorming complete.' handoff.

$NO_HUMAN

$STAY" "${FLAGS[@]}"
      RC=$?
      dt_plan_loop
      dt_spec
      dt_build
      ;;
  esac
fi

FINISHED=1
cd / || true
if [ "$RC_LABEL" = timeout ]; then
  record_results timeout
  exit 124
fi
record_results "$RC"
exit "$RC"
