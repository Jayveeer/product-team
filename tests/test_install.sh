#!/usr/bin/env bash
# Tests install.sh / uninstall.sh against a temp copy of the repo and a fake HOME.
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
real_repo="$(cd "$here/.." && pwd)"

tmp="$(mktmp_space)"
trap 'rm -rf "$tmp"' EXIT

# Temp copy of the repo so the stub agent is never created in the real tree.
repo="$tmp/repo copy"
mkdir -p "$repo/scripts" "$repo/agents" "$repo/skills/product-team"
cp "$real_repo/scripts/install.sh" "$real_repo/scripts/uninstall.sh" "$repo/scripts/" 2>/dev/null
echo "stub" > "$repo/agents/pt-planner.md"
echo "stub" > "$repo/skills/product-team/SKILL.md"

export HOME="$tmp/home dir"
mkdir -p "$HOME"

# repo not at $HOME/product-team: refused, nothing linked (hooks would not be found)
assert_exit 1 bash "$repo/scripts/install.sh"
assert_eq 0 "$([ -e "$HOME/.claude" ] && echo 1 || echo 0)" "wrong location: nothing installed"
ln -s "$repo" "$HOME/product-team"

# (a) install links agent and skill to the repo
assert_exit 0 bash "$repo/scripts/install.sh"
assert_eq "$repo/agents/pt-planner.md" "$(readlink "$HOME/.claude/agents/pt-planner.md")" "agent symlink target"
assert_eq "$repo/skills/product-team" "$(readlink "$HOME/.claude/skills/product-team")" "skill symlink target"
assert_exit 0 bash "$repo/scripts/install.sh"   # idempotent

# links to agents that were removed from the repo go; foreign dangling links stay
ln -s "$repo/agents/pt-gone.md" "$HOME/.claude/agents/pt-gone.md"
ln -s /nonexistent/x.md "$HOME/.claude/agents/foreign.md"
assert_exit 0 bash "$repo/scripts/install.sh"
assert_eq 0 "$([ -L "$HOME/.claude/agents/pt-gone.md" ] && echo 1 || echo 0)" "link to a removed agent is cleaned up"
assert_eq 1 "$([ -L "$HOME/.claude/agents/foreign.md" ] && echo 1 || echo 0)" "foreign dangling link kept"
rm "$HOME/.claude/agents/foreign.md"

# unrelated file survives uninstall; our links are removed
echo keep > "$HOME/.claude/agents/other.md"
assert_exit 0 bash "$repo/scripts/uninstall.sh"
assert_eq 0 "$([ -L "$HOME/.claude/agents/pt-planner.md" ] && echo 1 || echo 0)" "agent link removed (c)"
assert_eq 0 "$([ -L "$HOME/.claude/skills/product-team" ] && echo 1 || echo 0)" "skill link removed"
assert_eq keep "$(cat "$HOME/.claude/agents/other.md")" "unrelated file untouched (c)"

# uninstall leaves a symlink pointing elsewhere alone
ln -s /nonexistent/elsewhere "$HOME/.claude/agents/pt-planner.md"
assert_exit 0 bash "$repo/scripts/uninstall.sh"
assert_eq /nonexistent/elsewhere "$(readlink "$HOME/.claude/agents/pt-planner.md")" "foreign symlink untouched"
rm "$HOME/.claude/agents/pt-planner.md"

# (b) pre-existing regular file blocks install, stays untouched
echo mine > "$HOME/.claude/agents/pt-planner.md"
assert_exit 1 bash "$repo/scripts/install.sh"
assert_eq mine "$(cat "$HOME/.claude/agents/pt-planner.md")" "regular file untouched (b)"

finish_tests
