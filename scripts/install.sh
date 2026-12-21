#!/usr/bin/env bash
# Symlink agents and the product-team skill into $HOME/.claude.
# Removes links to agents this repo no longer has.
# Refuses (exit 1) if a non-symlink of the same name already exists, or if this
# repo is not at $HOME/product-team: the agents call their guard hooks by that
# path, and a hook that cannot be found does not block anything.
repo="$(cd "$(dirname "$0")/.." && pwd)"
claude="$HOME/.claude"
rc=0

if ! [ "$HOME/product-team" -ef "$repo" ]; then
  echo "install: this repo must be at $HOME/product-team (it is at $repo)." >&2
  echo "install: move it there, or run: ln -s \"$repo\" \"$HOME/product-team\"" >&2
  exit 1
fi

for tool in git jq node; do
  command -v "$tool" >/dev/null 2>&1 || { echo "install: $tool is required but was not found" >&2; exit 1; }
done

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

for l in "$claude"/agents/*.md; do
  [ -L "$l" ] && [ ! -e "$l" ] || continue
  case "$(readlink "$l")" in "$repo"/agents/*) rm "$l" ;; esac
done

for f in "$repo"/agents/*.md; do
  [ -e "$f" ] || continue
  link "$f" "$claude/agents/$(basename "$f")"
done

if [ -d "$repo/skills/product-team" ]; then
  link "$repo/skills/product-team" "$claude/skills/product-team"
fi

exit "$rc"
