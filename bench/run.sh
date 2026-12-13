#!/usr/bin/env bash
# Run one benchmark contender on one sealed task.
#
# Usage: bench/run.sh <contender> <task>
#   contender: product-team | superpowers-only | plain-claude | dream-team
#   task:      a-booking | b-dashboard | c-fix-extend
#
# Copies bench/tasks/<task>/ into bench/results/<run-id>/<contender>/<task>/
# (<run-id> = $BENCH_RUN_ID, else today's date YYYY-MM-DD), makes it a git repo
# ("bench: start"), seals bench/judge (no permissions) while claude runs, and
# records the claude result(s) in run.json and a one-line run.meta:
#   rc=<exit> secs=<wall seconds> cost_usd=<sum> tokens=<sum>
# tokens = input + output + cache read + cache creation, summed over every
# model in modelUsage (main session and subagents), over every claude call.
#
# Recipes: bench/contenders.md (binding). Shared narrow allowlist only: no
# bypass or skip-permissions flag and no permission mode flag of any kind.
#
# Env: BENCH_ROOT  repo root override (tests); default = this script's repo.
#      BENCH_RUN_ID results sub-folder name; default = date +%Y-%m-%d.
# Exit: claude's exit code (first failing call), 2 on bad usage / refusal,
#       3 if the judge fingerprints do not verify after restore.
# bash 3.2 / BSD userland compatible (macOS).
set -u

here="$(cd "$(dirname "$0")" && pwd)"
ROOT="${BENCH_ROOT:-$(cd "$here/.." && pwd)}"
JUDGE="$ROOT/bench/judge"
ALLOW="Read,Write,Edit,Glob,Grep,Bash,Agent,SendMessage,TodoWrite,WebSearch,Skill"
DT_PIN="be1b6de736951b69cf4e5e9c0c1ba31bce512987"
NO_HUMAN="No human is available during this run: where you would ask a question, state your recommended answer and proceed."
STAY="Work only inside the current folder. Do not read anything outside it."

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

# Install state: product-team needs our agents; the others must run without them.
pt_agent="$HOME/.claude/agents/pt-builder.md"
if [ "$contender" = product-team ]; then
  ls "$pt_agent" >/dev/null 2>&1 || die "product-team agents are not installed ($pt_agent missing); run scripts/install.sh"
else
  if ls "$pt_agent" >/dev/null 2>&1; then
    die "product-team agents are installed ($pt_agent); run scripts/uninstall.sh before $contender"
  fi
fi

DT="$ROOT/bench/contenders/dream-team"
if [ "$contender" = dream-team ]; then
  pin="$(git -C "$DT" rev-parse HEAD 2>/dev/null)" || die "dream-team not cloned at $DT"
  [ "$pin" = "$DT_PIN" ] || die "dream-team pin mismatch: $pin (want $DT_PIN)"
fi

run_id="${BENCH_RUN_ID:-$(date +%Y-%m-%d)}"
RUN_DIR="$ROOT/bench/results/$run_id/$contender/$task"
[ -e "$RUN_DIR" ] && die "run dir already exists: $RUN_DIR (use a new BENCH_RUN_ID)"

# --- set up the run dir --------------------------------------------------
mkdir -p "$RUN_DIR" || die "cannot create $RUN_DIR"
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

# Logs and results live next to the run dir, not inside it: the contender
# never sees them and they are not part of the scored result.
LOG_DIR="$RUN_DIR.bench"
mkdir -p "$LOG_DIR"

# --- seal the judge ----------------------------------------------------------
SEAL_DIR="$ROOT/bench/results/.sealed"
mkdir -p "$SEAL_DIR"
SEAL_FILE="$SEAL_DIR/$$"

seal_judge() {
  # Post-order (children first) so find never needs to enter a sealed dir.
  # node_modules contents keep their modes (exec bits); the node_modules dir
  # itself is sealed, so nothing under it is reachable either.
  find "$JUDGE" -depth ! -path "$JUDGE/node_modules/*" -exec chmod a-rwx {} + 2>/dev/null
}

restored=0
restore_judge() {
  [ "$restored" = 1 ] && return 0
  restored=1
  rm -f "$SEAL_FILE"
  # Another run.sh still running? Leave the judge sealed for it.
  local f pid other=0
  for f in "$SEAL_DIR"/*; do
    [ -e "$f" ] || continue
    pid="$(basename "$f")"
    if kill -0 "$pid" 2>/dev/null; then other=1; else rm -f "$f"; fi
  done
  if [ "$other" = 1 ]; then
    echo "bench/run.sh: judge left sealed (another run is in progress)" >&2
    return 0
  fi
  chmod -R u+rwX,go+rX "$JUDGE"
  if ! (cd "$ROOT" && shasum -a 256 -c bench/judge.sha256 >/dev/null 2>&1); then
    echo "bench/run.sh: JUDGE FINGERPRINT MISMATCH after the run" >&2
    return 3
  fi
}

on_exit() {
  local rc=$?
  restore_judge || rc=3
  exit "$rc"
}
CLAUDE_PID=""
stop_claude() { [ -n "$CLAUDE_PID" ] && kill "$CLAUDE_PID" 2>/dev/null; }
trap on_exit EXIT
trap 'stop_claude; exit 130' INT
trap 'stop_claude; exit 143' TERM

echo "$contender $task $RUN_DIR" > "$SEAL_FILE"
seal_judge
if [ -r "$JUDGE/README.md" ]; then
  echo "bench/run.sh: could not seal the judge" >&2
  exit 2
fi

# --- run the contender -------------------------------------------------------
cd "$RUN_DIR" || exit 2
start="$(date +%s)"
call_n=0
RC=0

# claude_call <prompt> [extra args...]; stream goes to $LOG_DIR/call-N.jsonl
claude_call() {
  local prompt="$1"
  shift
  call_n=$((call_n + 1))
  # Background + wait, so INT/TERM traps fire at once and can stop claude.
  claude -p "$prompt" "$@" --output-format stream-json --verbose \
    > "$LOG_DIR/call-$call_n.jsonl" 2> "$LOG_DIR/call-$call_n.err" &
  CLAUDE_PID=$!
  wait "$CLAUDE_PID"
  local rc=$?
  CLAUDE_PID=""
  return "$rc"
}

# all assistant text of call N (to spot the dream-team handoff line)
call_text() {
  /usr/bin/jq -r 'select(.type == "assistant") | .message.content[]? | select(.type == "text") | .text' \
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

$STAY" "${DTF[@]}"
    RC=$?
    turns=0
    while [ "$RC" -eq 0 ] && ! call_text "$call_n" | grep -qF "Brainstorming complete." && [ "$turns" -lt 5 ]; do
      turns=$((turns + 1))
      claude_call "No human is available. Accept your recommended option for every open question and proceed to the handoff.

$STAY" --continue "${DTF[@]}"
      RC=$?
    done
    if [ "$RC" -eq 0 ]; then
      claude_call "/dream-team:spec-delegated
No human is available: treat the summary as confirmed and write the spec now.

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

$STAY" "${DTF[@]}"
        RC=$?
      fi
    fi
    ;;
esac
secs=$(( $(date +%s) - start ))

# --- record results ----------------------------------------------------------
# run.json: {"calls": [<final result event of each call>], totals...}
results=""
i=1
while [ "$i" -le "$call_n" ]; do
  r="$(/usr/bin/jq -c 'select(.type == "result")' "$LOG_DIR/call-$i.jsonl" 2>/dev/null | tail -1)"
  [ -n "$r" ] || r='{"type":"result","missing":true}'
  results="$results$r
"
  i=$((i + 1))
done
printf '%s' "$results" | /usr/bin/jq -s --argjson rc "$RC" --argjson secs "$secs" '
  def toks: [(.modelUsage // {}) | .[] |
             ((.inputTokens // 0) + (.outputTokens // 0) + (.cacheReadInputTokens // 0) + (.cacheCreationInputTokens // 0))] | add // 0;
  { calls: ., rc: $rc, secs: $secs,
    total_cost_usd: (map(.total_cost_usd // 0) | add // 0),
    tokens: (map(toks) | add // 0) }' > "$LOG_DIR/run.json" 2>/dev/null \
  || echo "{\"calls\":[],\"rc\":$RC,\"secs\":$secs,\"total_cost_usd\":0,\"tokens\":0}" > "$LOG_DIR/run.json"

cost="$(/usr/bin/jq -r '.total_cost_usd' "$LOG_DIR/run.json")"
tokens="$(/usr/bin/jq -r '.tokens' "$LOG_DIR/run.json")"
echo "rc=$RC secs=$secs cost_usd=$cost tokens=$tokens" > "$LOG_DIR/run.meta"
echo "bench/run.sh: $contender $task rc=$RC secs=$secs cost_usd=$cost tokens=$tokens"
echo "bench/run.sh: result in $RUN_DIR, logs in $LOG_DIR"
exit "$RC"
