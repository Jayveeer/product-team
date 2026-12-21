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

echo "PT_ALLOW_ONLY mode (writes only inside the listed globs)"
# env_probe <code> <msg> <json> <VAR=value>...: run the hook with extra env.
env_probe() {
  local want="$1" msg="$2" json="$3" rc
  shift 3
  rc="$(printf '%s' "$json" | env "$@" /bin/bash "$hook" >/dev/null 2>&1; echo $?)"
  assert_eq "$want" "$rc" "$msg"
}
QA_ALLOW='tests/e2e/**:playwright.config.*'
fj() { jq -cn --arg t "$1" --arg f "$2" --arg d "${3:-$proj}" '{tool_name:$t,tool_input:{file_path:$f},cwd:$d}'; }
env_probe 2 "allow-only e2e: Write src/a.js blocked" "$(fj Write src/a.js)" "PT_ALLOW_ONLY=tests/e2e/**"
env_probe 0 "allow-only e2e: Write tests/e2e/a.spec.ts allowed" "$(fj Write tests/e2e/a.spec.ts)" "PT_ALLOW_ONLY=tests/e2e/**"
env_probe 0 "allow-only e2e: Edit abs tests/e2e allowed" "$(fj Edit "$proj/tests/e2e/a.spec.ts")" "PT_ALLOW_ONLY=tests/e2e/**"
env_probe 0 "allow-only e2e: Write scratch in /tmp allowed" "$(fj Write /tmp/pt-x.mjs)" "PT_ALLOW_ONLY=tests/e2e/**"
env_probe 2 "allow-only e2e: Write elsewhere outside the project blocked" "$(fj Write "$HOME/pt-x.txt")" "PT_ALLOW_ONLY=tests/e2e/**"
env_probe 2 "allow-only e2e: Write /tmp/../ escape blocked" "$(fj Write /tmp/../etc/pt-x)" "PT_ALLOW_ONLY=tests/e2e/**"
env_probe 2 "allow-only e2e: Write ../ escape blocked" "$(fj Write tests/e2e/../../src/a.js)" "PT_ALLOW_ONLY=tests/e2e/**"
env_probe 0 "allow-only qa: Write playwright.config.ts allowed" "$(fj Write playwright.config.ts)" "PT_ALLOW_ONLY=$QA_ALLOW"
env_probe 2 "allow-only qa: Write package.json blocked" "$(fj Write package.json)" "PT_ALLOW_ONLY=$QA_ALLOW"
env_probe 2 "allow-only qa: NotebookEdit src blocked" \
  "$(jq -cn --arg d "$proj" '{tool_name:"NotebookEdit",tool_input:{notebook_path:"src/n.ipynb"},cwd:$d}')" "PT_ALLOW_ONLY=$QA_ALLOW"
env_probe 0 "allow-only planner: Write .product-team/spec.md allowed" "$(fj Write .product-team/spec.md)" "PT_ALLOW_ONLY=.product-team/spec.md"
env_probe 2 "allow-only planner: Write .product-team/state.json blocked" "$(fj Write .product-team/state.json)" "PT_ALLOW_ONLY=.product-team/spec.md"
env_probe 2 "allow-only planner: Write src/index.html blocked" "$(fj Write src/index.html)" "PT_ALLOW_ONLY=.product-team/spec.md"
env_probe 2 "allow-only: fingerprint copy still blocked" "$(fj Write "$HOME/.product-team-runs/a/integrity.sha256")" "PT_ALLOW_ONLY=**"
env_probe 0 "allow-only: Read src unaffected" "$(jq -cn --arg d "$proj" '{tool_name:"Read",tool_input:{file_path:"src/app.js"},cwd:$d}')" "PT_ALLOW_ONLY=$QA_ALLOW"
env_probe 2 "allow-only + explicit PT_PROTECT both apply" "$(fj Write tests/e2e/a.spec.ts)" "PT_ALLOW_ONLY=$QA_ALLOW" "PT_PROTECT=tests/e2e/**"
touch "$proj/src/app.js"
for c in "echo x > src/a.js" "echo x > a.js" "sed -i '' s/a/b/ src/app.js" "rm -rf src" "rm -rf tests" \
  "rm -rf ." "rm -rf .." "cp /tmp/x \"$proj/src/app.js\"" "cat x | tee package.json" "mv tests/e2e/a.spec.ts src/a.js"; do
  env_probe 2 "allow-only qa: bash [$c] blocked" "$(bash_json "$c")" "PT_ALLOW_ONLY=$QA_ALLOW"
done
for c in "echo x > tests/e2e/a.spec.ts" "sed -i '' s/a/b/ tests/e2e/a.spec.ts" "rm -rf tests/e2e/old" \
  "npx playwright test tests/e2e/a.spec.ts 2>&1 | tee /tmp/pw.txt" "npx playwright test > /tmp/out.txt" \
  "curl -s -o /dev/null -w '%{http_code}' http://localhost:4173/pt-no-such-page" "cat src/app.js" "npx playwright test"; do
  env_probe 0 "allow-only qa: bash [$c] allowed" "$(bash_json "$c")" "PT_ALLOW_ONLY=$QA_ALLOW"
done
env_probe 2 "allow-only qa: lead-only git still blocked" "$(bash_json "git checkout main")" "PT_ALLOW_ONLY=$QA_ALLOW"
env_probe 2 "allow-only qa: update-snapshots still blocked" "$(bash_json "npx playwright test -u")" "PT_ALLOW_ONLY=$QA_ALLOW"
echo "PT_ALLOW_ONLY set but empty: no project writes at all (reviewer/security)"
env_probe 2 "empty allow-only: Write src blocked" "$(fj Write src/a.js)" "PT_ALLOW_ONLY="
env_probe 2 "empty allow-only: bash write src blocked" "$(bash_json "echo x > src/a.js")" "PT_ALLOW_ONLY="
env_probe 0 "empty allow-only: npm test allowed" "$(bash_json "npm test 2>&1 | tail -40")" "PT_ALLOW_ONLY="
env_probe 0 "empty allow-only: git diff allowed" "$(bash_json "git diff main...HEAD")" "PT_ALLOW_ONLY="
env_probe 0 "empty allow-only: write to /tmp allowed" "$(bash_json "npm audit --json > /tmp/audit.json")" "PT_ALLOW_ONLY="
for c in "node -e \"console.log(1)\"" "git diff main...HEAD > /tmp/d.txt" "git log main..HEAD > /tmp/x" \
  "git log origin/main..HEAD > /tmp/x" "python3 -c \"print(1)\" > /tmp/p.txt" "node -e \"const a = b.c; console.log(a > 1)\"" \
  "perl -e \"print 1\"" "npm view lodash.merge version > /tmp/v.txt" "node -e \"console.log(\\\`a\\\` < 2, {x: 1})\" > /tmp/q" \
  "bash -c 'npm test 2>&1 | tail -5' > /tmp/t.txt" "node -e \"console.log('a;b|c&d')\""; do
  env_probe 0 "empty allow-only: bash [$c] allowed" "$(bash_json "$c")" "PT_ALLOW_ONLY="
done
for c in "echo x > a.js" "echo hi >notes.txt" "touch newfile" "node -e \"require('fs').writeFileSync('src/a.js','x')\"" \
  "perl -pi -e s/a/b/ src/app.js" "cp /tmp/x README.md" "git diff > review.patch" "bash -c 'echo hi > src/a.js'" \
  "sh -c \"cd /tmp && echo x\" > out.txt" "eval \"echo hi > src/a.js\""; do
  env_probe 2 "empty allow-only: bash [$c] blocked" "$(bash_json "$c")" "PT_ALLOW_ONLY="
done
nl='
'
for c in "node -e \"${nl}require('fs').writeFileSync('src/a.js','x')\"" \
  "python3 -c \"${nl}open('src/a.js','w').write('x')\"" \
  "node -e \"const fs = require('fs');${nl}fs.writeFileSync('src/a.js', 'x')${nl}\" && echo done"; do
  env_probe 2 "empty allow-only: multi-line bash [$c] blocked" "$(bash_json "$c")" "PT_ALLOW_ONLY="
done
for c in "node -e \"${nl}console.log(1)${nl}\"" "python3 -c \"${nl}print(1)\" > /tmp/p.txt" \
  "git diff main...HEAD${nl}git log main..HEAD > /tmp/x"; do
  env_probe 0 "empty allow-only: multi-line bash [$c] allowed" "$(bash_json "$c")" "PT_ALLOW_ONLY="
done
env_probe 2 "empty allow-only: second line write blocked" "$(bash_json "npm test${nl}echo x > src/a.js")" "PT_ALLOW_ONLY="
for c in "python3 -m http.server 4173" "python3 -m http.server 4173 --directory tests/e2e" \
  "cp /tmp/x \"$proj/tests/e2e/a.spec.ts\"" "node -e \"console.log(1)\" > /tmp/n.txt"; do
  env_probe 0 "allow-only qa: bash [$c] allowed" "$(bash_json "$c")" "PT_ALLOW_ONLY=$QA_ALLOW"
done
env_probe 2 "allow-only qa: bash cp into quoted src path with spaces blocked" \
  "$(bash_json "cp /tmp/x \"$proj/src/new file.js\"")" "PT_ALLOW_ONLY=$QA_ALLOW"
run_hook "$(fj Write src/a.js)"
assert_eq 0 "$RC" "allow-only unset: Write src allowed (default mode unchanged)"

echo "PT_DENY_READ mode (QA judges the product through the browser)"
QA_DENY='src/**:app/**:lib/**:components/**:pages/**:*.js:*.ts:*.css'
rj() { jq -cn --arg t "$1" --arg f "$2" --arg d "${3:-$proj}" '{tool_name:$t,tool_input:{file_path:$f},cwd:$d}'; }
gj() { # tool path pattern
  jq -cn --arg t "$1" --arg p "$2" --arg q "$3" --arg d "$proj" \
    '{tool_name:$t,tool_input:({pattern:$q} + (if $p == "" then {} else {path:$p} end)),cwd:$d}'
}
env_probe 2 "deny-read src: Read src/app.js blocked" "$(rj Read src/app.js)" "PT_DENY_READ=src/**"
env_probe 0 "deny-read src: Read tests/e2e/a.spec.ts allowed" "$(rj Read tests/e2e/a.spec.ts)" "PT_DENY_READ=src/**"
env_probe 2 "deny-read src: Bash cat src/app.js blocked" "$(bash_json "cat src/app.js")" "PT_DENY_READ=src/**"
RC="$(rj Read src/app.js | PT_DENY_READ='src/**' /bin/bash "$hook" 2>&1 >/dev/null)"
case "$RC" in *"pt: src/app.js is not readable for this role"*) assert_eq 1 1 "deny-read stderr" ;;
  *) assert_eq "pt: src/app.js is not readable for this role..." "$RC" "deny-read stderr" ;; esac
mkdir -p "$proj/lib" "$proj/deep/x"
qa_env() { echo "PT_DENY_READ=$QA_DENY"; echo "PT_ALLOW_ONLY=$QA_ALLOW"; }
qprobe() { env_probe "$1" "qa deny-read: $2" "$3" "PT_DENY_READ=$QA_DENY" "PT_ALLOW_ONLY=$QA_ALLOW"; }
qprobe 2 "Read abs src/app.js" "$(rj Read "$proj/src/app.js")"
qprobe 2 "Read src/x/y.ts" "$(rj Read src/x/y.ts)"
qprobe 2 "Read lib/util.js" "$(rj Read lib/util.js)"
qprobe 2 "Read deep/x/site.css (basename glob)" "$(rj Read deep/x/site.css)"
qprobe 2 "Read index.js" "$(rj Read index.js)"
qprobe 0 "Read tests/e2e/helpers.ts (exempt)" "$(rj Read tests/e2e/helpers.ts)"
qprobe 0 "Read playwright.config.ts (exempt)" "$(rj Read playwright.config.ts)"
qprobe 0 "Read .product-team/spec.md" "$(rj Read .product-team/spec.md)"
qprobe 0 "Read package.json" "$(rj Read package.json)"
qprobe 0 "Read outside project" "$(rj Read "$HOME/product-team/skills/product-team/references/production-ready.md")"
qprobe 2 "Grep path src" "$(gj Grep src foo)"
qprobe 2 "Grep no path (project root)" "$(gj Grep "" foo)"
qprobe 2 "Grep path ." "$(gj Grep . foo)"
qprobe 2 "Grep path lib/util.js" "$(gj Grep lib/util.js foo)"
qprobe 0 "Grep path tests/e2e" "$(gj Grep tests/e2e AC-1)"
qprobe 0 "Grep path .product-team/spec.md" "$(gj Grep .product-team/spec.md AC-)"
qprobe 2 "Glob pattern src/**/*.js" "$(gj Glob "" 'src/**/*.js')"
qprobe 2 "Glob pattern **/*.ts" "$(gj Glob "" '**/*.ts')"
qprobe 0 "Glob pattern tests/e2e/**/*.ts" "$(gj Glob "" 'tests/e2e/**/*.ts')"
qprobe 0 "Glob path tests/e2e" "$(gj Glob tests/e2e '**/*.ts')"
for c in "cat src/app.js" "head -n 5 src/app.js" "less lib/util.js" "grep -r foo ." "grep -rn foo src" \
  "grep -R foo" "rg foo" "find . -name '*.js'" "git show HEAD:src/app.js" "tail deep/x/site.css" \
  "cat *.js" "cat src/*" "node -e \"console.log(require('fs').readFileSync('src/app.js','utf8'))\"" "ls src"; do
  qprobe 2 "bash [$c]" "$(bash_json "$c")"
done
for c in "cat tests/e2e/a.spec.ts" "cat .product-team/spec.md" "grep -rn AC-1 tests/e2e" "npx playwright test" \
  "npx playwright test --project=webkit --grep @smoke" "curl -s http://localhost:4173/app.js" \
  "grep -oE 'AC-[0-9]+' .product-team/spec.md | sort -u" "cat playwright.config.ts" "ls tests/e2e"; do
  qprobe 0 "bash [$c]" "$(bash_json "$c")"
done
env_probe 0 "deny-read unset: Read src allowed" "$(rj Read src/app.js)" "PT_PROTECT=tests/e2e/**"

echo "cd / git -C to the project root itself is not a write target (smoke run 1)"
expect_bash 0 "cd \"$proj\" && node -e 'require(\"fs\").writeFileSync(\"package.json\",\"{}\")'"
expect_bash 0 "cd '$proj' && python3 make.py src/x.png"
expect_bash 0 "cd \"$proj/\" && curl -s http://localhost:4173/ > /tmp/pt-page.html"
expect_bash 0 "git -C \"$proj\" add src/a.js && git -C \"$proj\" commit -qm x && node -v"
expect_bash 0 "cd ${proj// /\\ } && node build.js"
expect_bash 2 "cd \"$proj\" && rm -rf tests/e2e"
expect_bash 2 "cd \"$proj\" && rm -rf ."
expect_bash 2 "cd \"$proj\"/tests/e2e && node gen.js > a.spec.ts"
expect_bash 2 "cd \"$proj/tests/e2e\" && node gen.js"
expect_bash 2 "rm -rf \"$proj\""
expect_bash 2 "cd \"$proj\" && echo x > \"$proj/tests/e2e/a.spec.ts\""
env_probe 0 "allow-only qa: cd root && node scratch in /tmp" "$(bash_json "cd \"$proj\" && node /tmp/pt-x.cjs > /tmp/pt-out.txt")" "PT_ALLOW_ONLY=tests/e2e/**:playwright.config.*"
env_probe 2 "allow-only qa: cd root && write src blocked" "$(bash_json "cd \"$proj\" && echo x > src/a.js")" "PT_ALLOW_ONLY=tests/e2e/**:playwright.config.*"

echo "lone '/' is the root only as a write target (fix round 1, I3)"
tab="$(printf '\t')"
css_heredoc="cat > src/grid.css <<'EOF'${nl}.page { display: grid; }${nl}.wide { grid-column: 1 / -1; }${nl}EOF"
js_heredoc="cat > /tmp/pt-shots.cjs <<'EOF'${nl}const base = process.argv[2];${nl}await page.goto(base + '/');${nl}const half = w / 2;${nl}EOF"
for c in "node -e \"u.split('/')\"" "node -e \"console.log(a / 2)\"" "python3 -c 'print(3/4)'" \
  "python3 -c 'print(3 / 4)'" "node -e 'console.log((1 + 2)/(3 + 4))'" "$css_heredoc" "$js_heredoc"; do
  expect_bash 0 "$c"
  [ "$c" = "$css_heredoc" ] && continue # writes src/: the builder's, not the reviewer's
  env_probe 0 "reviewer allow-only: bash [$c] allowed" "$(bash_json "$c")" "PT_ALLOW_ONLY=.product-team/design-review/**"
done
env_probe 2 "reviewer allow-only: css heredoc into src still blocked" "$(bash_json "$css_heredoc")" "PT_ALLOW_ONLY=.product-team/design-review/**"
for c in "rm -rf /" "rm -rf //" "cp x /" "echo x > /" "echo x >> //" "mv a.txt /" "tee / < x" "chmod -R 777 /" \
  "rm -rf \"/\"" "node -e 'x' && rm -rf /" "bash -c 'rm -rf /'" "eval \"rm -rf /\"" "sudo rm -rf /" "dd if=x of=/"; do
  expect_bash 2 "$c"
  env_probe 2 "reviewer allow-only: bash [$c] blocked" "$(bash_json "$c")" "PT_ALLOW_ONLY=.product-team/design-review/**"
done
expect_bash 2 "rm -rf /."
expect_bash 2 "cd / && rm -rf tests/e2e"
echo "lone '/' with any write-form command stays blocked (fix round 2)"
for c in "tar -xf a.tar -C /" "find / -name x -delete" "find / -name spec.md -exec cp x {} ;" "unzip a.zip -d /" \
  "wget -P / http://x" "sed -i s/a/b/ /" "sed -i '' s/a/b/ /" "perl -pi -e s/a/b/ /" "curl -o / http://x" \
  "curl --output-dir / -O http://x/a" "python3 -c 'print(1)' > /" "node -e 'x' /" \
  "bash <<'EOF'${nl}rm -rf /${nl}EOF" "sh -s <<EOF${nl}cp x /${nl}EOF"; do
  expect_bash 2 "$c"
  env_probe 2 "reviewer allow-only: bash [$c] blocked" "$(bash_json "$c")" "PT_ALLOW_ONLY=.product-team/design-review/**"
done
echo "round 3: escaped quotes and pipes into a shell are not blanked"
for c in "node -e \\\"x; cp x / \\\"" "python3 -c \\'a; cp x / \\'" \
  "cat <<EOF | bash${nl}cp x /${nl}EOF" "cat <<'EOF' | /bin/sh${nl}rm -rf /${nl}EOF" \
  "cat <<EOF | env FOO=1 zsh${nl}cp x /${nl}EOF" \
  "node -e \"process.stdout.write('cp x /')\" | sh" "python3 -c 'print(\"rm -rf /\")' | bash" \
  "perl -e 'print qq(cp x /)' | /usr/bin/env dash" "node -e 'console.log(1 / 2, \"cp x /\")' | ksh -s"; do
  expect_bash 2 "$c"
  env_probe 2 "reviewer allow-only: bash [$c] blocked" "$(bash_json "$c")" "PT_ALLOW_ONLY=.product-team/design-review/**"
done
expect_bash 0 "node -e \"console.log(6 / 3)\" | head -1"
expect_bash 0 "cat <<'EOF' | grep x > /tmp/pt-g.txt${nl}a / b${nl}EOF"
for c in "node <<'EOF'${nl}console.log(6 / 3)${nl}EOF" "python3 - <<'EOF'${nl}print(3 / 4)${nl}EOF" \
  "cat <<-EOF > /tmp/pt-n.txt${nl}${tab}a / b${nl}${tab}EOF"; do
  expect_bash 0 "$c"
done

echo "PT_GIT_DENY: extra git subcommands reserved for the lead (designer)"
gd() { env_probe "$1" "git-deny: $2" "$(bash_json "$2")" "PT_ALLOW_ONLY=.product-team/design.md" "PT_GIT_DENY=add:commit:stash:push"; }
for c in "git add .product-team/spec.md" "git commit -qm x" "git -C . commit -am x" "git stash" "git push" \
  "cd src && git add -A" "git status && git add ."; do
  gd 2 "$c"
done
for c in "git diff" "git log --oneline -3" "git show HEAD:.product-team/spec.md" "git status --short" "git stash list"; do
  gd 0 "$c"
done
env_probe 0 "git-deny unset: git add allowed" "$(bash_json "git add src/a.js")" "PT_PROTECT=tests/e2e/**"

echo "design team: allow-only globs read from the real agent files"
# agent_allow <agent>: the PT_ALLOW_ONLY value in agents/<agent>.md (first one).
agent_allow() { sed -n "s/.*PT_ALLOW_ONLY='\([^']*\)'.*/\1/p" "$here/../agents/$1.md" 2>/dev/null | head -n 1; }
DREV_ALLOW="$(agent_allow pt-design-reviewer)"
assert_eq yes "$([ -n "$DREV_ALLOW" ] && echo yes)" "pt-design-reviewer sets a PT_ALLOW_ONLY list"
TESTER_ALLOW="$(agent_allow pt-tester)"
TESTER_DENY="$(sed -n "s/.*PT_DENY_READ='\([^']*\)'.*/\1/p" "$here/../agents/pt-tester.md" | head -n 1)"
assert_eq yes "$([ -n "$TESTER_ALLOW" ] && [ -n "$TESTER_DENY" ] && echo yes)" "pt-tester sets write and read limits"
tz() { env_probe "$1" "tester: $2" "$3" "PT_ALLOW_ONLY=$TESTER_ALLOW" "PT_DENY_READ=$TESTER_DENY"; }
tz 0 "Write acceptance tests allowed" "$(fj Write tests/e2e/pt/acceptance.pt.mjs)"
tz 0 "Write a /tmp script allowed" "$(fj Write /tmp/pt-x.mjs)"
tz 2 "Write the client's own browser tests blocked" "$(fj Write tests/e2e/theirs.spec.ts)"
tz 0 "Read the plan allowed" "$(rj Read .product-team/plan.md)"
tz 0 "Read its own tests allowed" "$(rj Read tests/e2e/pt/a.pt.mjs)"
for f in src/app.js server.js index.html styles.css main.py server/db.go index.php; do
  tz 2 "Read $f blocked" "$(rj Read "$f")"
  tz 2 "bash [cat $f] blocked" "$(bash_json "cat $f")"
  tz 2 "Write $f blocked" "$(fj Write "$f")"
done
tz 2 "Write .product-team/plan.md blocked" "$(fj Write .product-team/plan.md)"
for c in "PT_BASE_URL=http://localhost:4173 PT_PAGES=/,/book npx playwright test --reporter=line 2>&1 | tail -40" \
  "curl -s -X POST http://localhost:4173/api/x -d '{}'" "node /tmp/pt-probe.cjs" "cat .product-team/plan.md"; do
  tz 0 "bash [$c] allowed" "$(bash_json "$c")"
done
touch "$proj/menu.html"; mkdir -p "$proj/tests/e2e/pt"
nl='
'
for c in "npx playwright test acceptance.pt.mjs" "for p in / /menu.html; do curl -s -o /dev/null -w '%{http_code}' \"http://localhost:4173\$p\"; done" \
  "cat > /tmp/x.mjs <<'EOF'${nl}for (const u of ['/', '/about']) await page.goto('menu.html');${nl}EOF${nl}node /tmp/x.mjs" \
  "cat > tests/e2e/pt/a.pt.mjs <<'EOF'${nl}const pages=['/', 'menu.html', 'src/app.js'];${nl}EOF" \
  "PT_BASE_URL=http://localhost:1 npx playwright test -c tests/e2e/pt/pt.config.mjs --project=webkit 2>&1 | tail -40" \
  "npx playwright test -c tests/e2e/pt/pt.config.mjs tests/e2e/pt/a.pt.mjs -g AC-1 > /tmp/o.txt" \
  "git status --short" "git log --oneline -5" "git diff --stat" "git diff -- tests/e2e/pt/a.pt.mjs" "git show HEAD:.product-team/plan.md"; do
  tz 0 "bash [$c] allowed" "$(bash_json "$c")"
done
for c in "git show" "git show HEAD" "git diff main...HEAD" "git log -p" "git log --patch -3" "git blame README.md" "git show HEAD~1:menu.html" \
  "git diff -- tests/e2e/pt/a.pt.mjs src/app.js" "git -C . show HEAD" "cat server/db.go" "npx playwright test; cat menu.html" \
  "node <<'EOF'${nl}require('fs').readFileSync('src/app.js')${nl}EOF" "cat > src/a.js <<'EOF'${nl}x${nl}EOF" \
  "for p in / /x; do rm -rf \$p; curl -s http://localhost:1; done" "for p in src/a.js; do curl -s http://localhost:1 -o \$p; done" \
  "node -e \"require('fs').readFileSync('src/app.js')\""; do
  tz 2 "bash [$c] blocked" "$(bash_json "$c")"
done
rm -f "$proj/menu.html"
dr() { env_probe "$1" "design-reviewer: $2" "$3" "PT_ALLOW_ONLY=$DREV_ALLOW"; }
for c in "mkdir -p .product-team/design-review" \
  "npx playwright screenshot --browser=webkit --viewport-size=375,812 http://localhost:4173/ .product-team/design-review/home-webkit-375.png" \
  "node \"\$HOME/product-team/scripts/pt-design-shots.cjs\" --base \"\$URL\" --out .product-team/design-review/phase-1-round-2 --pages home,book --engines webkit,chromium,firefox --widths 375,768,1440" \
  "NODE_PATH=\"\$PWD/node_modules\" node /tmp/pt-shots.cjs" "rm -f .product-team/design-review/*.png" \
  "node /tmp/pt-shots.cjs > .product-team/design-review/log.txt" "git diff main...HEAD" "npx playwright test --project=webkit" \
  "cat .product-team/design.md" "node /tmp/pt-contrast.cjs > /tmp/c.txt"; do
  dr 0 "bash [$c] allowed" "$(bash_json "$c")"
done
for c in "echo x > src/a.css" "echo x > .product-team/design.md" "echo x > .product-team/design-tokens.css" \
  "sed -i '' s/a/b/ src/app.js" "rm -rf .product-team" "cp /tmp/x.png tests/e2e/x.png" "git checkout main" \
  "npx playwright test -u"; do
  dr 2 "bash [$c] blocked" "$(bash_json "$c")"
done

echo "bad input fails closed"
run_hook "not json"
assert_eq 2 "$RC" "unparseable input blocked"

finish_tests
