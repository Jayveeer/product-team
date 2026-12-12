#!/usr/bin/env bash
# Tests hooks/require-green.sh (Stop/SubagentStop gate: lint + types + tests).
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
hook="$here/../hooks/require-green.sh"
fx="$here/fixtures"

tmp="$(mktmp_space)"
trap 'rm -rf "$tmp"' EXIT
unset CLAUDE_PROJECT_DIR

# setup <fixture> -> echoes a fresh copy under a path containing a space
setup() {
  mkdir -p "$tmp/Client Sites"
  local d
  d="$(mktemp -d "$tmp/Client Sites/Foo.XXXXXX")"
  cp -R "$fx/$1/." "$d/"
  echo "$d"
}

run_hook() { # dir
  ERR="$(jq -nc --arg d "$1" '{cwd:$d,session_id:"s",stop_hook_active:false}' | /bin/bash "$hook" 2>&1 >/dev/null)"
  RC=$?
}

echo "pass fixture"
d="$(setup proj-node-pass)"
run_hook "$d"
assert_eq 0 "$RC" "passing node project allows stop"

echo "fail fixture"
d="$(setup proj-node-fail)"
run_hook "$d"
assert_eq 2 "$RC" "failing node project blocks"
case "$ERR" in *broken_widget_renders*) r=yes ;; *) r=no ;; esac
assert_eq yes "$r" "stderr contains failing test name"
assert_eq 1 "$(cat "$d/.product-team/.green-attempts")" "counter incremented"

echo "static fixture (no package.json)"
d="$(setup proj-static)"
run_hook "$d"
assert_eq 0 "$RC" "static project with no checks passes"

echo "loop breaker"
d="$(setup proj-node-fail)"
for i in 1 2 3 4 5; do
  run_hook "$d"
  assert_eq 2 "$RC" "block $i"
done
run_hook "$d"
assert_eq 0 "$RC" "sixth call allows stop"
assert_eq false "$(jq -r .green "$d/.product-team/state.json")" "state.json green=false"
assert_eq 5 "$(cat "$d/.product-team/.green-attempts")" "counter stays at 5 after breaker trips"
run_hook "$d"
assert_eq 0 "$RC" "later stops allowed immediately"

echo "state.json preserved when present"
d="$(setup proj-node-fail)"
mkdir -p "$d/.product-team"
echo '{"phase":"build"}' > "$d/.product-team/state.json"
for i in 1 2 3 4 5 6; do run_hook "$d"; done
assert_eq build "$(jq -r .phase "$d/.product-team/state.json")" "existing state keys kept"
assert_eq false "$(jq -r .green "$d/.product-team/state.json")" "green=false added"

echo "pass resets counter"
d="$(setup proj-node-fail)"
run_hook "$d"; run_hook "$d"
cp "$fx/proj-node-pass/package.json" "$fx/proj-node-pass/test.js" "$d/"
run_hook "$d"
assert_eq 0 "$RC" "fixed project passes"
assert_eq 0 "$(cat "$d/.product-team/.green-attempts")" "counter reset on pass"

echo "pass clears stale green=false"
d="$(setup proj-node-pass)"
mkdir -p "$d/.product-team"
echo '{"phase":"qa","green":false}' > "$d/.product-team/state.json"
run_hook "$d"
assert_eq true "$(jq -r .green "$d/.product-team/state.json")" "green=true after pass"
assert_eq qa "$(jq -r .phase "$d/.product-team/state.json")" "other keys kept"
d="$(setup proj-static)"
run_hook "$d"
assert_eq no "$([ -e "$d/.product-team/state.json" ] && echo yes || echo no)" "no state.json created on pass"

echo "failing check output not pushed out by later passing check"
d="$(setup proj-node-pass)"
cat > "$d/package.json" <<'J'
{"scripts":{"lint":"echo LINT_BROKEN_HERE; exit 1","test":"node -e \"for(var i=0;i<100;i++)console.log('passing line '+i)\""}}
J
run_hook "$d"
assert_eq 2 "$RC" "lint failure blocks"
case "$ERR" in *LINT_BROKEN_HERE*) r=yes ;; *) r=no ;; esac
assert_eq yes "$r" "lint failure in stderr despite long passing test output"
case "$ERR" in *"passing line 5"*) r=yes ;; *) r=no ;; esac
assert_eq no "$r" "passing check output not emitted"

echo "checks.sh overrides"
d="$(setup proj-node-pass)"
mkdir -p "$d/.product-team"
printf '#!/bin/sh\necho custom_check_failed\nexit 1\n' > "$d/.product-team/checks.sh"
run_hook "$d"
assert_eq 2 "$RC" "failing checks.sh blocks even if npm passes"
case "$ERR" in *custom_check_failed*) r=yes ;; *) r=no ;; esac
assert_eq yes "$r" "checks.sh output on stderr"
printf '#!/bin/sh\nexit 0\n' > "$d/.product-team/checks.sh"
d2="$(setup proj-node-fail)"
mkdir -p "$d2/.product-team"
cp "$d/.product-team/checks.sh" "$d2/.product-team/checks.sh"
run_hook "$d2"
assert_eq 0 "$RC" "passing checks.sh wins over failing npm test"

echo "default npm test script is skipped"
d="$(setup proj-static)"
echo '{"scripts":{"test":"echo \"Error: no test specified\" && exit 1"}}' > "$d/package.json"
run_hook "$d"
assert_eq 0 "$RC" "npm default test placeholder skipped"

echo "tsconfig without typescript"
d="$(setup proj-static)"
echo '{"scripts":{}}' > "$d/package.json"
echo '{}' > "$d/tsconfig.json"
run_hook "$d"
assert_eq 2 "$RC" "tsconfig with no tsc available blocks"
case "$ERR" in *tsc*) r=yes ;; *) r=no ;; esac
assert_eq yes "$r" "message mentions tsc"

echo "project root from CLAUDE_PROJECT_DIR"
d="$(setup proj-node-fail)"
mkdir -p "$d/sub"
ERR="$(jq -nc --arg d "$d/sub" '{cwd:$d}' | CLAUDE_PROJECT_DIR="$d" /bin/bash "$hook" 2>&1 >/dev/null)"
assert_eq 2 "$?" "checks run at CLAUDE_PROJECT_DIR, not cwd"

finish_tests
