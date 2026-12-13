# Shared helpers for bench/run.sh and bench/score.sh. Source it; needs $ROOT.
# bash 3.2 / BSD userland compatible (macOS).

LOCK_DIR="$ROOT/bench/.locks"           # gitignored; never sealed
SEAL_MODES="$LOCK_DIR/seal-modes"       # "<mode>\t<path>" saved before sealing

# What a contender (and the fresh reviewer) must not be able to read.
# The judge is sealed file by file; the others by their top folder (mode 000).
JUDGE="$ROOT/bench/judge"
seal_tops() {
  printf '%s\n' "$ROOT/.superpowers" "$ROOT/.git" "$ROOT/bench/results" \
    "$HOME/.product-team-runs/bench-private"
}

kill_tree() { # pid: kill the process and all its descendants (children first)
  local c
  for c in $(pgrep -P "$1" 2>/dev/null); do kill_tree "$c"; done
  kill "$1" 2>/dev/null
}

# run_to secs cmd...: run an executable with a time limit (no `timeout` on
# macOS); 124 on timeout. The command runs in its own process group (perl
# setpgrp), and the whole group is killed on timeout and after it exits.
# The pgid is appended to $RUN_TO_PGID_FILE (if set) so an EXIT trap can kill
# it even when run_to was called from a subshell; RUN_TO_PID/RUN_TO_WATCH are
# set while it runs (useful when called in the main shell).
RUN_TO_PID=""
RUN_TO_WATCH=""
kill_group() { # pgid: TERM, then KILL, the whole process group
  kill -TERM -- "-$1" 2>/dev/null || return 0
  sleep 1
  kill -KILL -- "-$1" 2>/dev/null
  return 0
}
run_to() {
  local secs="$1" p w rc flag
  shift
  flag="$(mktemp "${TMPDIR:-/tmp}/bench-to.XXXXXX")"
  rm -f "$flag"
  perl -e 'setpgrp(0, 0); exec @ARGV or die "exec $ARGV[0]: $!\n"' "$@" &
  p=$!
  RUN_TO_PID=$p
  [ -n "${RUN_TO_PGID_FILE:-}" ] && echo "$p" >> "$RUN_TO_PGID_FILE"
  ( sleep "$secs"; : > "$flag"; kill_tree "$p"; kill_group "$p" ) >/dev/null 2>&1 &
  w=$!
  RUN_TO_WATCH=$w
  wait "$p"
  rc=$?
  kill_tree "$w"
  wait "$w" 2>/dev/null
  kill -KILL -- "-$p" 2>/dev/null   # anything it left behind in its group
  # forget the pgid once the group is gone, so a reused pid is never killed later
  [ -n "${RUN_TO_PGID_FILE:-}" ] && [ -f "$RUN_TO_PGID_FILE" ] && sed -i '' "/^$p\$/d" "$RUN_TO_PGID_FILE"
  RUN_TO_PID=""
  RUN_TO_WATCH=""
  if [ -e "$flag" ]; then rm -f "$flag"; return 124; fi
  return "$rc"
}

# --- locks: one shared lock folder for run.sh (run-<pid>) and score.sh (score-<pid>)
live_locks() { # kind: print live lock files of that kind; remove stale ones
  local f pid
  [ -d "$LOCK_DIR" ] || return 0
  for f in "$LOCK_DIR/$1"-*; do
    [ -e "$f" ] || continue
    pid="${f##*-}"
    if kill -0 "$pid" 2>/dev/null; then echo "$f"; else rm -f "$f"; fi
  done
}
take_lock() { # kind info: create <kind>-<pid>
  mkdir -p "$LOCK_DIR" && echo "$2" > "$LOCK_DIR/$1-$$"
}
drop_lock() { rm -f "$LOCK_DIR/$1-$$"; }

# --- sealing ---------------------------------------------------------------
seal_judge_files() {
  # Post-order (children first) so find never needs to enter a sealed dir.
  # node_modules contents keep their modes (exec bits); the node_modules dir
  # itself is sealed, so nothing under it is reachable. (BSD `chmod -R a-rwx`
  # seals the top dir first and then cannot descend.)
  [ -d "$JUDGE" ] && find "$JUDGE" -depth ! -path "$JUDGE/node_modules/*" -exec chmod a-rwx {} + 2>/dev/null
  return 0
}

unseal_all() { # restore saved top-folder modes and judge read access
  local mode path
  if [ -f "$SEAL_MODES" ]; then
    while IFS="$(printf '\t')" read -r mode path; do
      [ -n "$path" ] && [ -e "$path" ] && chmod "$mode" "$path"
    done < "$SEAL_MODES"
    rm -f "$SEAL_MODES"
  fi
  [ -d "$JUDGE" ] && chmod -R u+rwX,go+rX "$JUDGE" 2>/dev/null
  return 0
}

seal_all() {
  local p
  unseal_all   # recover a stale seal from a crashed run first (keeps true modes)
  mkdir -p "$LOCK_DIR"
  : > "$SEAL_MODES"
  while read -r p; do
    [ -e "$p" ] || continue
    printf '%s\t%s\n' "$(stat -f '%Lp' "$p")" "$p" >> "$SEAL_MODES"
  done <<EOF
$(seal_tops)
EOF
  seal_judge_files
  while IFS="$(printf '\t')" read -r _ p; do chmod 000 "$p"; done < "$SEAL_MODES"
}

judge_verifies() { (cd "$ROOT" && shasum -a 256 -c bench/judge.sha256 >/dev/null 2>&1); }
