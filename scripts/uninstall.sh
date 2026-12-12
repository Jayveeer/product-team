#!/usr/bin/env bash
# Remove only symlinks under $HOME/.claude that point into this repo.
repo="$(cd "$(dirname "$0")/.." && pwd)"
claude="$HOME/.claude"

unlink_ours() {
  local p="$1" target
  [ -L "$p" ] || return 0
  target="$(readlink "$p")"
  case "$target" in
    "$repo"/*) rm "$p" ;;
  esac
}

for p in "$claude"/agents/* "$claude/skills/product-team"; do
  unlink_ours "$p"
done
exit 0
