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
unset PT_PROTECT CLAUDE_PROJECT_DIR

# run_hook <json>: sets RC and ERR
run_hook() {
  ERR="$(printf '%s' "$1" | /bin/bash "$hook" 2>&1 >/dev/null)"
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
expect_file 2 write-checks
expect_file 2 edit-state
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
expect_bash 2 "echo 0 > .product-team/.green-attempts"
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
RC="$(fixture edit-src | PT_PROTECT='src/**' /bin/bash "$hook" >/dev/null 2>&1; echo $?)"
assert_eq 2 "$RC" "src blocked when PT_PROTECT=src/**"
RC="$(fixture edit-e2e | PT_PROTECT='src/**' /bin/bash "$hook" >/dev/null 2>&1; echo $?)"
assert_eq 0 "$RC" "e2e allowed when PT_PROTECT excludes it"

echo "symlinked cwd (/tmp vs /private/tmp style)"
ln -s "$proj" "$tmp/link proj"
run_hook "$(jq -c --arg d "$tmp/link proj" --arg f "$proj/tests/e2e/a.spec.ts" \
  '{tool_name:"Write",tool_input:{file_path:$f,content:"x"},cwd:$d}' <<<'{}')"
assert_eq 2 "$RC" "physical path under symlinked cwd blocked"

echo "project root: cwd is a subdirectory"
file_json() { # tool path cwd
  jq -cn --arg t "$1" --arg f "$2" --arg d "$3" '{tool_name:$t,tool_input:{file_path:$f},cwd:$d}'
}
root_probe() { # code msg json [CLAUDE_PROJECT_DIR]
  local rc
  rc="$(printf '%s' "$3" | CLAUDE_PROJECT_DIR="$4" /bin/bash "$hook" >/dev/null 2>&1; echo $?)"
  assert_eq "$1" "$rc" "$2"
}
sub="$proj/src"
root_probe 2 "env root: Write ../tests/e2e from src" "$(file_json Write ../tests/e2e/x.spec.ts "$sub")" "$proj"
root_probe 2 "env root: Write abs e2e from src" "$(file_json Write "$proj/tests/e2e/x.spec.ts" "$sub")" "$proj"
root_probe 2 "env root: Edit abs workflow from src" "$(file_json Edit "$proj/.github/workflows/ci.yml" "$sub")" "$proj"
root_probe 0 "env root: Write src file from src" "$(file_json Write "$sub/app.js" "$sub")" "$proj"
root_probe 2 "env root: bash sed ../tests/e2e from src" "$(bash_json "sed -i '' s/a/b/ '$proj/tests/e2e/a.spec.ts'" "$sub")" "$proj"
root_probe 2 "env root: bash rm -rf .. from src" "$(bash_json "rm -rf ..; true" "$sub")" "$proj"
gproj="$tmp/git proj"
mkdir -p "$gproj/src" "$gproj/.github/workflows"
git -C "$gproj" init -q
root_probe 2 "git root: Write ../.github/workflows from src" "$(file_json Write ../.github/workflows/ci.yml "$gproj/src")" ""
root_probe 2 "git root: Write abs playwright.config from src" "$(file_json Write "$gproj/playwright.config.ts" "$gproj/src")" ""
root_probe 0 "git root: Write src file" "$(file_json Write "$gproj/src/a.js" "$gproj/src")" ""
root_probe 2 "cwd still checked: Write tests/e2e under subdir cwd" "$(file_json Write tests/e2e/x.ts "$sub")" "$proj"

echo "tool-mediated rewrites"
expect_bash 2 "npx playwright test --update-snapshots"
expect_bash 2 "npx playwright test -u"
expect_bash 2 "npx playwright test --update-snapshots=all"
expect_bash 2 "npx prettier -w ."
expect_bash 2 "npx prettier -w tests/e2e"
expect_bash 2 "npx playwright codegen -o tests/e2e/new.spec.ts http://localhost:3000"
expect_bash 2 "npx playwright codegen --output tests/e2e/new.spec.ts"
expect_bash 2 "npx playwright codegen --output=tests/e2e/new.spec.ts"
expect_bash 2 "sed --in-place=.bak s/a/b/ tests/e2e/a.spec.ts"
expect_bash 2 "ditto /tmp/x tests/e2e"
expect_bash 0 "npx prettier -w src"
expect_bash 0 "npx prettier --check ."
expect_bash 0 "npx playwright test --reporter=list"
expect_bash 0 "curl -o /tmp/out.html http://localhost:3000"

echo "pathless git / patch rewrites (reserved for the lead)"
expect_lead() { # command
  run_hook "$(bash_json "$1")"
  assert_eq 2 "$RC" "lead-only [$1] exit"
  case "$ERR" in
    *"reserved for the lead"*) assert_eq 1 1 "lead-only [$1] stderr" ;;
    *) assert_eq "...reserved for the lead..." "$ERR" "lead-only [$1] stderr" ;;
  esac
}
for c in "git reset --hard HEAD~1" "git checkout main" "git clean -fdx" "git stash" \
  "git stash pop" "git stash apply" "git apply x.patch" "patch -p1 < x.patch" \
  "git am < x.mbox" "git merge main" "git pull" "git rebase main" "git revert HEAD" \
  "git cherry-pick abc123" "git switch -f main" "git switch --discard-changes main" \
  "git restore src/app.js" "git -C src reset --hard" "npm test && git stash"; do
  expect_lead "$c"
done
for c in "git status" "git diff" "git log --oneline" "git add src/app.js" \
  "git commit -m 'fix: patch the reset button'" "git switch -c feature" "git stash list" \
  "git reset HEAD src/app.js" "git show HEAD:tests/e2e/a.spec.ts"; do
  expect_bash 0 "$c"
done

echo "integrity snapshots are lead-only"
expect_snap() { # command
  run_hook "$(bash_json "$1")"
  assert_eq 2 "$RC" "snapshot [$1] exit"
  case "$ERR" in
    *"pt: integrity snapshots are lead-only"*) assert_eq 1 1 "snapshot [$1] stderr" ;;
    *) assert_eq "pt: integrity snapshots are lead-only" "$ERR" "snapshot [$1] stderr" ;;
  esac
}
for c in "bash ~/product-team/scripts/pt-integrity.sh snapshot ." \
  "/Users/x/product-team/scripts/pt-integrity.sh snapshot \"$proj\"" \
  "./scripts/pt-integrity.sh snapshot ." "sh scripts/pt-integrity.sh snapshot ." \
  "/bin/bash \"/Users/x/product team/scripts/pt-integrity.sh\" snapshot ." \
  "bash -c 'pt-integrity.sh snapshot .'" "npm test && bash pt-integrity.sh snapshot ." \
  "s=snapshot; bash pt-integrity.sh \$s ."; do
  expect_snap "$c"
done
expect_bash 0 "bash ~/product-team/scripts/pt-integrity.sh verify ."
expect_bash 0 "npm test && bash scripts/pt-integrity.sh verify \"$proj\""

echo "lead-only fingerprint copy (~/.product-team-runs)"
for c in "rm -rf ~/.product-team-runs" "rm -rf \$HOME/.product-team-runs" "rm -rf \"\$HOME/.product-team-runs\"" \
  "rm -rf /Users/x/.product-team-runs" "echo x > ~/.product-team-runs/abc/integrity.sha256" \
  "cp /tmp/forged ~/.product-team-runs/abc/integrity.sha256" "mv /tmp/forged \${HOME}/.product-team-runs/abc/integrity.sha256" \
  "sed -i '' 1d ~/.product-team-runs/abc/integrity.sha256" "tee ~/.product-team-runs/abc/integrity.sha256 < /tmp/f" \
  "truncate -s0 ~/.product-team-runs/abc/integrity.sha256" "ln -sfn /tmp/x ~/.product-team-runs/abc" \
  "cd ~ && rm -rf .product-team-runs" "rm -rf ~/.product-team-r*" "rm -rf ~" "rm -rf \$HOME"; do
  expect_bash 2 "$c"
done
expect_bash 0 "cat ~/.product-team-runs/abc/integrity.sha256"
expect_bash 0 "ls -la \$HOME/.product-team-runs"
for t in Write Edit MultiEdit; do
  for f in "$HOME/.product-team-runs/abc/integrity.sha256" "~/.product-team-runs/abc/integrity.sha256" \
    "/Users/x/.product-team-runs/abc/integrity.sha256"; do
    run_hook "$(jq -nc --arg t "$t" --arg f "$f" --arg d "$proj" '{tool_name:$t,tool_input:{file_path:$f},cwd:$d}')"
    assert_eq 2 "$RC" "$t $f blocked"
  done
done
run_hook "$(jq -nc --arg d "$proj" '{tool_name:"Read",tool_input:{file_path:"~/.product-team-runs/abc/integrity.sha256"},cwd:$d}')"
assert_eq 0 "$RC" "Read of fingerprint copy allowed"

echo "bad input fails closed"
run_hook "not json"
assert_eq 2 "$RC" "unparseable input blocked"

finish_tests
