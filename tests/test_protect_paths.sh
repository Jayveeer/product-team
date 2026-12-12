#!/usr/bin/env bash
# Tests hooks/protect-paths.sh (PreToolUse guard for protected paths).
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
hook="$here/../hooks/protect-paths.sh"
fx="$here/fixtures/hook-input"

tmp="$(mktmp_space)"
trap 'rm -rf "$tmp"' EXIT
proj="$tmp/Client Sites/Foo"
mkdir -p "$proj/tests/e2e" "$proj/src" "$proj/.product-team" "$proj/.github/workflows"
unset PT_PROTECT

# run_hook <json>: sets RC and ERR
run_hook() {
  ERR="$(printf '%s' "$1" | bash "$hook" 2>&1 >/dev/null)"
  RC=$?
}

fixture() { # name -> json with __CWD__ replaced by the project dir
  local j
  j="$(cat "$fx/$1.json")"
  printf '%s' "${j//__CWD__/$proj}"
}

bash_json() { # command [cwd]
  jq -c --arg c "$1" --arg d "${2:-$proj}" '.tool_input.command=$c | .cwd=$d' "$fx/bash-template.json"
}

expect_file() { # code fixture [path-in-message]
  run_hook "$(fixture "$2")"
  assert_eq "$1" "$RC" "fixture $2 exit"
  if [ "$1" = 2 ]; then
    case "$ERR" in
      *"pt: "*" is protected for this role"*) assert_eq 1 1 "fixture $2 stderr" ;;
      *) assert_eq "pt: <path> is protected for this role" "$ERR" "fixture $2 stderr" ;;
    esac
  fi
}

expect_bash() { # code command
  run_hook "$(bash_json "$2")"
  assert_eq "$1" "$RC" "bash [$2] exit"
  if [ "$1" = 2 ]; then
    case "$ERR" in
      *"is protected for this role"*) assert_eq 1 1 "bash [$2] stderr" ;;
      *) assert_eq "pt: <path> is protected for this role" "$ERR" "bash [$2] stderr" ;;
    esac
  fi
}

echo "file tools: blocked"
expect_file 2 edit-e2e
expect_file 2 write-spec
expect_file 2 edit-abs-e2e
expect_file 2 multiedit-workflow
expect_file 2 notebook-e2e
expect_file 2 write-pwconfig
expect_file 2 edit-dotdot

# exact stderr text
run_hook "$(fixture edit-e2e)"
assert_eq "pt: tests/e2e/home.spec.ts is protected for this role" "$ERR" "exact stderr text"

echo "file tools: allowed"
expect_file 0 edit-src
expect_file 0 write-abs-src
expect_file 0 write-unit-test
expect_file 0 read-e2e

echo "bash: blocked"
expect_bash 2 "sed -i '' s/a/b/ tests/e2e/a.spec.ts"
expect_bash 2 "echo x > tests/e2e/a.spec.ts"
expect_bash 2 "echo x >tests/e2e/a.spec.ts"
expect_bash 2 "echo x >> .product-team/spec.md"
expect_bash 2 "rm -rf tests/e2e"
expect_bash 2 "rm -rf tests"
expect_bash 2 "rm tests/e2e/*.ts"
expect_bash 2 "mv tests/e2e/a.spec.ts /tmp/x"
expect_bash 2 "cp /tmp/x tests/e2e/a.spec.ts"
expect_bash 2 "cat x | tee tests/e2e/a.spec.ts"
expect_bash 2 "truncate -s 0 playwright.config.ts"
expect_bash 2 "git checkout -- tests/e2e/a.spec.ts"
expect_bash 2 "git restore .github/workflows/ci.yml"
expect_bash 2 "cd src && sed -i.bak s/a/b/ ../tests/e2e/a.spec.ts"
expect_bash 2 "sed -i '' s/a/b/ \"$proj/tests/e2e/a.spec.ts\""
expect_bash 2 "printf x > '$proj/.product-team/spec.md'"
expect_bash 2 "perl -pi -e s/a/b/ tests/e2e/a.spec.ts"
expect_bash 2 "find tests/e2e -name '*.ts' -delete"
expect_bash 2 "bash -c 'echo hi>tests/e2e/a.spec.ts'"
expect_bash 2 "rm -rf ."
expect_bash 2 "rm playwright.*"
expect_bash 2 "echo x > Tests/E2E/a.spec.ts"

echo "bash: allowed"
expect_bash 0 "npx playwright test"
expect_bash 0 "npx playwright test tests/e2e/home.spec.ts 2>&1"
expect_bash 0 "cat tests/e2e/a.spec.ts"
expect_bash 0 "grep -rn foo tests/e2e > /dev/null"
expect_bash 0 "echo x > src/a.js"
expect_bash 0 "rm -rf src/build && cp a.js src/b.js"
expect_bash 0 "sed -i '' s/a/b/ src/app.js"
expect_bash 0 "git status"

echo "PT_PROTECT override"
run_hook "$(fixture edit-src)"
assert_eq 0 "$RC" "src allowed by default"
RC="$(fixture edit-src | PT_PROTECT='src/**' bash "$hook" >/dev/null 2>&1; echo $?)"
assert_eq 2 "$RC" "src blocked when PT_PROTECT=src/**"
RC="$(fixture edit-e2e | PT_PROTECT='src/**' bash "$hook" >/dev/null 2>&1; echo $?)"
assert_eq 0 "$RC" "e2e allowed when PT_PROTECT excludes it"

echo "symlinked cwd (/tmp vs /private/tmp style)"
ln -s "$proj" "$tmp/link proj"
run_hook "$(jq -c --arg d "$tmp/link proj" --arg f "$proj/tests/e2e/a.spec.ts" \
  '{tool_name:"Write",tool_input:{file_path:$f,content:"x"},cwd:$d}' <<<'{}')"
assert_eq 2 "$RC" "physical path under symlinked cwd blocked"

echo "bad input fails closed"
run_hook "not json"
assert_eq 2 "$RC" "unparseable input blocked"

finish_tests
