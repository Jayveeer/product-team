#!/usr/bin/env bash
# Read-only preflight checks for the /product-team lead. Changes nothing:
# never runs git init, commit, stash or switch (the lead does that, or the user).
#
# Usage: pt-preflight.sh <project-root>
# Checks, in order:
#   1. Bypass mode: refuse when any ancestor process was started with
#      --dangerously-skip-permissions or --permission-mode bypassPermissions,
#      or a settings file sets permissions.defaultMode to bypassPermissions
#      ($HOME/.claude/settings.json, <root>/.claude/settings.json,
#      <root>/.claude/settings.local.json).
#   2. Session project dir: hooks judge paths against $CLAUDE_PROJECT_DIR, so it
#      must resolve to <root>. When it is not set (the lead's Bash usually does
#      not see it), the working dir of the Claude process $CLAUDE_PID must.
#   3. Git: <root> its own repo, clean (untracked files count), on a branch.
# Output (stdout, exit 0), one line:
#   git=none empty=<yes|no>     no repo; empty ignores .product-team, .DS_Store
#   git=parent empty=<yes|no>   inside another repo, not its own top level
#   git=repo branch=<name>      own repo, clean
#   git=repo branch=<name> dirty=yes resume=<stage>
#                               uncommitted files left by an interrupted run of this
#                               job (state.json is unfinished and names this branch)
# Exit:  0 ok; 1 refused (reason on stderr, starting "pt: "); 2 usage error.
# bash 3.2 / BSD userland compatible (macOS).

refuse() { echo "pt: $1" >&2; exit 1; }

[ "$#" -eq 1 ] || { echo "usage: pt-preflight.sh <project-root>" >&2; exit 2; }
root="$(cd "$1" 2>/dev/null && pwd -P)" || { echo "pt-preflight: no such project directory: $1" >&2; exit 2; }

# 1. bypass mode
bypass_msg="this session runs in bypass permissions mode. /product-team never runs with permission checks off. Restart Claude Code without --dangerously-skip-permissions / bypassPermissions and run /product-team again."
pid="$PPID"
i=0
while [ -n "$pid" ] && [ "$pid" -gt 1 ] && [ "$i" -lt 40 ]; do
  args="$(ps -o args= -p "$pid" 2>/dev/null)"
  case "$args" in
    *--dangerously-skip-permissions* | *"--permission-mode bypassPermissions"* | *--permission-mode=bypassPermissions*)
      refuse "$bypass_msg" ;;
  esac
  pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
  i=$((i + 1))
done
for f in "$HOME/.claude/settings.json" "$root/.claude/settings.json" "$root/.claude/settings.local.json"; do
  [ -f "$f" ] || continue
  if [ "$(jq -r '.permissions.defaultMode // empty' "$f" 2>/dev/null)" = bypassPermissions ]; then
    refuse "$bypass_msg (set in $f)"
  fi
done

# 2. session project dir
if [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then
  pd="$(cd "$CLAUDE_PROJECT_DIR" 2>/dev/null && pwd -P)"
  [ "$pd" = "$root" ] ||
    refuse "CLAUDE_PROJECT_DIR is '$CLAUDE_PROJECT_DIR', not the project root '$root'. The guard hooks judge paths against it. Start Claude Code in the project folder and run /product-team there."
elif [ -n "${CLAUDE_PID:-}" ]; then
  cwd="$(lsof -a -p "$CLAUDE_PID" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)"
  cwd="$(cd "$cwd" 2>/dev/null && pwd -P)"
  [ -n "$cwd" ] && [ "$cwd" = "$root" ] ||
    refuse "this Claude Code session was started in '${cwd:-unknown}', not the project root '$root' (CLAUDE_PROJECT_DIR for the guard hooks). Start Claude Code in the project folder and run /product-team there."
else
  refuse "cannot tell which folder this session's hooks treat as the project (no CLAUDE_PROJECT_DIR or CLAUDE_PID). Start Claude Code in the project folder and run /product-team there."
fi

# 3. git
is_empty() {
  local n
  n="$(ls -A "$root" | grep -vxE '\.product-team|\.DS_Store' | wc -l | tr -d ' ')"
  [ "$n" -eq 0 ] && echo yes || echo no
}
top="$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)"
if [ -z "$top" ]; then
  echo "git=none empty=$(is_empty)"
  exit 0
fi
top="$(cd "$top" && pwd -P)"
if [ "$top" != "$root" ]; then
  echo "git=parent empty=$(is_empty)"
  exit 0
fi
if [ -n "$(git -C "$root" status --porcelain 2>/dev/null)" ]; then
  # An interrupted /product-team run leaves half-finished files on its own branch.
  st="$root/.product-team/state.json"
  now="$(git -C "$root" symbolic-ref --short -q HEAD)"
  stage="$(jq -r --arg b "$now" 'select(.branch == $b and ($b | startswith("pt/"))) | .stage // empty' "$st" 2>/dev/null)"
  case "$stage" in
    "" | done | *[!a-z]*) ;;
    *) echo "git=repo branch=$now dirty=yes resume=$stage"; exit 0 ;;
  esac
  refuse "the project has uncommitted changes (git status is not clean). Please commit or stash them yourself, then run /product-team again. I will not commit, stash or discard your changes."
fi
branch="$(git -C "$root" symbolic-ref --short -q HEAD)" ||
  refuse "the project is on a detached HEAD. Please switch to a branch (e.g. git switch main), then run /product-team again."
echo "git=repo branch=$branch"
exit 0
