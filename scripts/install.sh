#!/usr/bin/env bash
# Symlink agents and the product-team skill into $HOME/.claude.
# Refuses (exit 1) if a non-symlink of the same name already exists.
repo="$(cd "$(dirname "$0")/.." && pwd)"
claude="$HOME/.claude"
rc=0

link() { # src dest
  local src="$1" dest="$2"
  if [ -L "$dest" ]; then
    ln -sfn "$src" "$dest"
  elif [ -e "$dest" ]; then
    echo "install: refusing, $dest exists and is not a symlink" >&2
    rc=1
  else
    ln -s "$src" "$dest"
  fi
}

mkdir -p "$claude/agents" "$claude/skills" || exit 1

for f in "$repo"/agents/*.md; do
  [ -e "$f" ] || continue
  link "$f" "$claude/agents/$(basename "$f")"
done

if [ -d "$repo/skills/product-team" ]; then
  link "$repo/skills/product-team" "$claude/skills/product-team"
fi

exit "$rc"
