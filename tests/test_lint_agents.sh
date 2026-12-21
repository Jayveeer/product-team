#!/usr/bin/env bash
# Tests scripts/lint-agents.sh (agent frontmatter + tool limit checks).
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
lint="$here/../scripts/lint-agents.sh"

tmp="$(mktmp_space)"
trap 'rm -rf "$tmp"' EXIT

GD='"$HOME/product-team/hooks/guard-deploy.sh"'
RG='"$HOME/product-team/hooks/require-green.sh"'
PP='"$HOME/product-team/hooks/protect-paths.sh"'

# agent <dir> <name> <frontmatter-extra> : writes <dir>/<name>.md
agent() {
  mkdir -p "$1"
  {
    echo "---"
    echo "name: $2"
    echo "description: Test agent $2."
    printf '%s\n' "$3"
    echo "---"
    echo "Body."
  } >"$1/$2.md"
}

hooks_block() { # pre-commands (newline separated) [stop-command]
  echo "hooks:"
  echo "  PreToolUse:"
  echo "    - matcher: \"Edit|Write|MultiEdit|NotebookEdit|Bash\""
  echo "      hooks:"
  printf '%s\n' "$1" | while IFS= read -r c; do
    [ -n "$c" ] || continue
    echo "        - type: command"
    echo "          command: '$c'"
  done
  if [ -n "$2" ]; then
    echo "  Stop:"
    echo "    - hooks:"
    echo "        - type: command"
    echo "          command: '$2'"
  fi
}

# A valid set of the roles the linter knows about.
good_set() { # dir
  local d="$1"
  agent "$d" pt-reviewer "model: opus
tools: Read, Grep, Glob, Bash, SendMessage
disallowedTools: Edit, Write, MultiEdit, NotebookEdit
$(hooks_block "$GD")"
  agent "$d" pt-builder "model: opus
tools: Bash, Read, Write, Edit, Grep, Glob
$(hooks_block "$PP
$GD" "$RG")"
}

# run_lint <dir>: sets RC and OUT
run_lint() {
  OUT="$(bash "$lint" "$1" 2>&1)"
  RC=$?
}

expect_violation() { # dir msg grep-pattern
  run_lint "$1"
  assert_eq 1 "$RC" "$2: exit 1"
  case "$OUT" in
    *$3*) assert_eq 1 1 "$2: message mentions [$3]" ;;
    *) assert_eq "*$3*" "$OUT" "$2: message" ;;
  esac
}

echo "valid fixture set"
d="$tmp/good"
good_set "$d"
run_lint "$d"
assert_eq 0 "$RC" "valid set passes ($OUT)"

echo "every agent needs a fixed, guarded tool list"
d="$tmp/builder-inherit"
good_set "$d"
agent "$d" pt-builder "model: opus
disallowedTools: WebFetch
$(hooks_block "$PP
$GD" "$RG")"
expect_violation "$d" "builder inheriting all tools" "no tools: list"
for t in Skill Agent Monitor mcp__claude_ai_Vercel__create_deployment "*"; do
  d="$tmp/builder-extra"
  good_set "$d"
  agent "$d" pt-builder "model: opus
tools: Bash, Read, $t
$(hooks_block "$PP
$GD" "$RG")"
  expect_violation "$d" "builder with $t" "not on the guarded list"
done

echo "reviewer with Edit allowed"
d="$tmp/rev-edit"
good_set "$d"
agent "$d" pt-reviewer "model: opus
tools: Read, Grep, Glob, Bash, Edit
$(hooks_block "$GD")"
expect_violation "$d" "reviewer with Edit in tools" "pt-reviewer"

echo "reviewer with no tools list and no disallowedTools (inherits Edit/Write)"
d="$tmp/rev-inherit"
good_set "$d"
agent "$d" pt-reviewer "model: opus
$(hooks_block "$GD")"
expect_violation "$d" "reviewer inheriting all tools" "Edit"

echo "security / release with Write"
d="$tmp/sec-write"
good_set "$d"
agent "$d" pt-security "model: opus
tools: Read, Grep, Glob, Bash, Write
$(hooks_block "$GD")"
expect_violation "$d" "security with Write" "pt-security"
d="$tmp/rel-multi"
good_set "$d"
agent "$d" pt-release "model: sonnet
tools: Bash, Read, MultiEdit
$(hooks_block "$GD")"
expect_violation "$d" "release with MultiEdit" "pt-release"

echo "builder without require-green"
d="$tmp/builder-nogreen"
good_set "$d"
agent "$d" pt-builder "model: opus
tools: Bash, Read, Write, Edit, Grep, Glob
$(hooks_block "$PP
$GD")"
expect_violation "$d" "builder without require-green" "require-green"

echo "refiner with require-green only as PreToolUse (not Stop)"
d="$tmp/refiner-pre"
good_set "$d"
agent "$d" pt-refiner "model: sonnet
$(hooks_block "$PP
$GD
$RG")"
expect_violation "$d" "refiner require-green not on Stop" "pt-refiner"

echo "agent without guard-deploy"
d="$tmp/no-gd"
good_set "$d"
agent "$d" pt-planner "model: opus
tools: Read, Grep, Glob, WebSearch, Write
$(hooks_block "PT_ALLOW_ONLY=.product-team/spec.md $PP")"
expect_violation "$d" "planner without guard-deploy" "guard-deploy"

echo "name must equal filename and start with pt-"
d="$tmp/name-mismatch"
good_set "$d"
agent "$d" pt-qa "model: opus
$(hooks_block "$GD")"
sed -i '' 's/^name: pt-qa$/name: pt-tester/' "$d/pt-qa.md"
expect_violation "$d" "name differs from filename" "pt-qa"
d="$tmp/no-prefix"
good_set "$d"
agent "$d" helper "model: opus
$(hooks_block "$GD")"
expect_violation "$d" "missing pt- prefix" "pt-"

echo "missing description / frontmatter"
d="$tmp/no-desc"
good_set "$d"
agent "$d" pt-qa "model: opus
$(hooks_block "$GD")"
sed -i '' '/^description:/d' "$d/pt-qa.md"
expect_violation "$d" "missing description" "description"
d="$tmp/no-fm"
good_set "$d"
printf 'Just a body.\n' >"$d/pt-qa.md"
expect_violation "$d" "no frontmatter" "frontmatter"

echo "referenced hook path must exist"
d="$tmp/missing-hook"
good_set "$d"
agent "$d" pt-qa "model: opus
$(hooks_block "$GD
\"\$HOME/product-team/hooks/no-such-hook.sh\"")"
expect_violation "$d" "missing hook script" "no-such-hook.sh"

echo "guard-deploy mentioned only in the body does not count"
d="$tmp/body-only"
good_set "$d"
printf -- '---\nname: pt-qa\ndescription: x\nmodel: opus\n---\nRun guard-deploy.sh yourself.\n' >"$d/pt-qa.md"
expect_violation "$d" "guard-deploy only in body" "guard-deploy"

echo "permissionMode is not used for safety"
d="$tmp/perm"
good_set "$d"
agent "$d" pt-qa "model: opus
permissionMode: acceptEdits
$(hooks_block "$GD")"
expect_violation "$d" "permissionMode present" "permissionMode"

echo "design team"
DESIGNER_PP="PT_ALLOW_ONLY='.product-team/design.md:.product-team/design-tokens.css:.product-team/spec.md' PT_GIT_DENY='add:commit:stash' $PP"
DREV_PP="PT_ALLOW_ONLY='.product-team/design-review/**' $PP"
d="$tmp/design-good"
good_set "$d"
agent "$d" pt-designer "model: opus
tools: Read, Grep, Glob, Write, Bash, WebSearch
$(hooks_block "$DESIGNER_PP
$GD")"
agent "$d" pt-design-reviewer "model: opus
tools: Read, Grep, Glob, Bash, SendMessage
disallowedTools: Edit, Write, MultiEdit, NotebookEdit
$(hooks_block "$DREV_PP
$GD")"
run_lint "$d"
assert_eq 0 "$RC" "valid designer + design-reviewer pass ($OUT)"
d="$tmp/designer-noallow"
good_set "$d"
agent "$d" pt-designer "model: opus
tools: Read, Grep, Glob, Write, Bash, WebSearch
$(hooks_block "$PP
$GD")"
expect_violation "$d" "designer without PT_ALLOW_ONLY" "pt-designer"
d="$tmp/designer-nopp"
good_set "$d"
agent "$d" pt-designer "model: opus
tools: Read, Grep, Glob, Write, Bash, WebSearch
$(hooks_block "$GD")"
expect_violation "$d" "designer without protect-paths" "PT_ALLOW_ONLY"
d="$tmp/designer-nogitdeny"
good_set "$d"
agent "$d" pt-designer "model: opus
tools: Read, Grep, Glob, Write, Bash, WebSearch
$(hooks_block "PT_ALLOW_ONLY='.product-team/design.md' $PP
$GD")"
expect_violation "$d" "designer without PT_GIT_DENY add/commit" "PT_GIT_DENY"
d="$tmp/designer-appcode"
good_set "$d"
agent "$d" pt-designer "model: opus
tools: Read, Grep, Glob, Write, Bash, WebSearch
$(hooks_block "PT_ALLOW_ONLY='.product-team/design.md:src/**' $PP
$GD")"
expect_violation "$d" "designer allowed outside .product-team/" "pt-designer"
d="$tmp/drev-write"
good_set "$d"
agent "$d" pt-design-reviewer "model: opus
tools: Read, Grep, Glob, Bash, SendMessage, Write
$(hooks_block "$DREV_PP
$GD")"
expect_violation "$d" "design-reviewer with Write" "pt-design-reviewer"
d="$tmp/drev-inherit"
good_set "$d"
agent "$d" pt-design-reviewer "model: opus
$(hooks_block "$DREV_PP
$GD")"
expect_violation "$d" "design-reviewer inheriting all tools" "Edit"
d="$tmp/drev-nopp"
good_set "$d"
agent "$d" pt-design-reviewer "model: opus
tools: Read, Grep, Glob, Bash, SendMessage
$(hooks_block "$GD")"
expect_violation "$d" "design-reviewer without allow-only hook" "pt-design-reviewer"
d="$tmp/drev-wide"
good_set "$d"
agent "$d" pt-design-reviewer "model: opus
tools: Read, Grep, Glob, Bash, SendMessage
$(hooks_block "PT_ALLOW_ONLY='.product-team/**' $PP
$GD")"
expect_violation "$d" "design-reviewer allowed beyond design-review/" "design-review"

echo "usage errors"
run_lint "$tmp/does-not-exist"
assert_eq 2 "$RC" "missing directory: exit 2"
mkdir -p "$tmp/empty"
run_lint "$tmp/empty"
assert_eq 2 "$RC" "no agent files: exit 2"

echo "the real agents/"
run_lint "$here/../agents"
assert_eq 0 "$RC" "agents/ passes the linter ($OUT)"
for n in pt-builder pt-tester pt-design-reviewer pt-security; do
  assert_eq 1 "$([ -f "$here/../agents/$n.md" ] && echo 1 || echo 0)" "agents/$n.md exists"
done

finish_tests
