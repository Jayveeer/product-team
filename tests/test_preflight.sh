#!/usr/bin/env bash
# Tests scripts/pt-preflight.sh: read-only checks the /product-team lead runs
# before anything else (bypass mode, session project dir, git state).
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
script="$here/../scripts/pt-preflight.sh"

tmp="$(mktmp_space)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home dir"
mkdir -p "$HOME/.claude"
unset CLAUDE_PID PT_BENCH_AUTO_APPROVE
export GIT_CONFIG_GLOBAL="$tmp/gitconfig" GIT_CONFIG_NOSYSTEM=1
printf '[user]\n\tname = t\n\temail = t@example.com\n[init]\n\tdefaultBranch = main\n' >"$GIT_CONFIG_GLOBAL"

run() { # project [extra args for the wrapper process]
  local p="$1"
  shift
  OUT="$(CLAUDE_PROJECT_DIR="${PDIR-$p}" /bin/bash -c '/bin/bash "$0" "$1"; exit $?' "$script" "$p" "$@" 2>&1)"
  RC=$?
}

new="$tmp/Client Sites/New Site"
mkdir -p "$new"

echo "new empty project"
run "$new"
assert_eq 0 "$RC" "empty dir without git exits 0"
assert_eq yes "$(printf '%s' "$OUT" | grep -qx 'git=none empty=yes' && echo yes)" "reports git=none empty=yes ($OUT)"
echo "<p>hi</p>" >"$new/index.html"
run "$new"
assert_eq yes "$(printf '%s' "$OUT" | grep -qx 'git=none empty=no' && echo yes)" "non-empty dir without git: empty=no"
mkdir -p "$new/.product-team" && touch "$new/.DS_Store" && rm "$new/index.html"
run "$new"
assert_eq yes "$(printf '%s' "$OUT" | grep -qx 'git=none empty=yes' && echo yes)" ".product-team and .DS_Store do not count"

echo "bypass mode refused"
run "$new" --dangerously-skip-permissions
assert_eq 1 "$RC" "--dangerously-skip-permissions in an ancestor exits 1"
assert_eq yes "$(printf '%s' "$OUT" | grep -q 'bypass' && echo yes)" "message names bypass"
run "$new" --permission-mode bypassPermissions
assert_eq 1 "$RC" "--permission-mode bypassPermissions exits 1"
run "$new" --permission-mode=bypassPermissions
assert_eq 1 "$RC" "--permission-mode=bypassPermissions exits 1"
run "$new" --permission-mode acceptEdits
assert_eq 0 "$RC" "acceptEdits is fine"
printf '{"permissions":{"defaultMode":"bypassPermissions"}}' >"$HOME/.claude/settings.json"
run "$new"
assert_eq 1 "$RC" "user settings defaultMode bypassPermissions exits 1"
rm "$HOME/.claude/settings.json"
mkdir -p "$new/.claude"
printf '{"permissions":{"defaultMode":"bypassPermissions"}}' >"$new/.claude/settings.local.json"
run "$new"
assert_eq 1 "$RC" "project local settings bypass exits 1"
rm -rf "$new/.claude"

echo "session project dir must be the project root"
PDIR="$tmp" run "$new"
assert_eq 1 "$RC" "CLAUDE_PROJECT_DIR elsewhere exits 1"
assert_eq yes "$(printf '%s' "$OUT" | grep -q 'CLAUDE_PROJECT_DIR' && echo yes)" "message names CLAUDE_PROJECT_DIR"
ln -s "$new" "$tmp/link to new"
PDIR="$tmp/link to new" run "$new"
assert_eq 0 "$RC" "symlink to the same dir is the same root"
(cd "$new" && exec sleep 30) &
spid=$!
OUT="$(env -u CLAUDE_PROJECT_DIR CLAUDE_PID="$spid" /bin/bash "$script" "$new" 2>&1)"
assert_eq 0 "$?" "no CLAUDE_PROJECT_DIR: session process cwd = root passes"
OUT="$(env -u CLAUDE_PROJECT_DIR CLAUDE_PID="$spid" /bin/bash "$script" "$tmp" 2>&1)"
assert_eq 1 "$?" "no CLAUDE_PROJECT_DIR: session cwd elsewhere exits 1"
kill "$spid" 2>/dev/null; wait "$spid" 2>/dev/null
OUT="$(env -u CLAUDE_PROJECT_DIR -u CLAUDE_PID /bin/bash "$script" "$new" 2>&1)"
assert_eq 1 "$?" "no way to know the session dir exits 1"

echo "existing repo"
repo="$tmp/Client Sites/Old Site"
mkdir -p "$repo" && git -C "$repo" init -q && echo a >"$repo/a.txt" && git -C "$repo" add . && git -C "$repo" commit -qm init
run "$repo"
assert_eq 0 "$RC" "clean repo on main exits 0 (lead branches off)"
assert_eq yes "$(printf '%s' "$OUT" | grep -qx 'git=repo branch=main' && echo yes)" "reports git=repo branch=main"
echo b >>"$repo/a.txt"
run "$repo"
assert_eq 1 "$RC" "dirty repo exits 1"
assert_eq yes "$(printf '%s' "$OUT" | grep -q 'commit or stash' && echo yes)" "asks the user to commit or stash"
assert_eq "M a.txt" "$(git -C "$repo" status --porcelain | sed 's/^ *//')" "nothing committed or stashed for the user"
git -C "$repo" checkout -q -- a.txt
echo new >"$repo/untracked.txt"
run "$repo"
assert_eq 1 "$RC" "untracked file counts as dirty"
rm "$repo/untracked.txt"
git -C "$repo" switch -qc pt/foo
run "$repo"
assert_eq yes "$(printf '%s' "$OUT" | grep -qx 'git=repo branch=pt/foo' && echo yes)" "resume on pt/<slug> branch"
echo "interrupted run: dirty files on the job's own branch"
mkdir -p "$repo/.product-team"
echo .product-team/state.json >"$repo/.gitignore"; git -C "$repo" add .gitignore; git -C "$repo" commit -qm ignore
echo half >"$repo/half.txt"
printf '{"branch":"pt/foo","stage":"build"}' >"$repo/.product-team/state.json"
run "$repo"
assert_eq "0 git=repo branch=pt/foo dirty=yes resume=build" "$RC $OUT" "offers to resume"
for s in '{"branch":"pt/foo","stage":"done"}' '{"branch":"pt/other","stage":"build"}' '{"branch":"pt/foo"}' 'broken'; do
  printf '%s' "$s" >"$repo/.product-team/state.json"
  run "$repo"
  assert_eq 1 "$RC" "dirty still refused with state $s"
done
git -C "$repo" switch -q main
printf '{"branch":"main","stage":"build"}' >"$repo/.product-team/state.json"
run "$repo"
assert_eq 1 "$RC" "dirty main is never resumed"
rm -rf "$repo/half.txt" "$repo/.product-team"
git -C "$repo" checkout -q --detach
run "$repo"
assert_eq 1 "$RC" "detached HEAD exits 1"

echo "project nested in another repo is not its own repo"
sub="$repo/sub site"
git -C "$repo" switch -q pt/foo
mkdir -p "$sub"
run "$sub"
assert_eq yes "$(printf '%s' "$OUT" | grep -qx 'git=parent empty=yes' && echo yes)" "reports git=parent ($OUT)"

echo "usage"
OUT="$(/bin/bash "$script" "$tmp/nope" 2>&1)"
assert_eq 2 "$?" "missing project dir exits 2"

finish_tests
