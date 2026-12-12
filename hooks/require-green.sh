#!/usr/bin/env bash
# Stop / SubagentStop hook: lint + types + tests must pass before stopping.
#
# Input: Claude Code Stop JSON on stdin ({"cwd":..., "session_id":..., ...}).
# Checks run at the project root ($CLAUDE_PROJECT_DIR, else git top level of
# cwd, else cwd). If .product-team/checks.sh exists it is the only check.
# Otherwise, when present: `npm run -s lint`, `npm run -s typecheck` (or
# `npx --no-install tsc --noEmit` when tsconfig.json exists), `npm test -s`
# (skipped when it is npm's "no test specified" placeholder). No package.json
# and no checks.sh means nothing to run: pass. E2E tests are not run here.
#
# Fail: exit 2, last 40 lines of failing output on stderr, bump
# .product-team/.green-attempts. Pass: reset counter, exit 0. After 5
# consecutive blocks: exit 0, reset counter, set "green": false in
# .product-team/state.json. Does not rely on stop_hook_active.
#
# bash 3.2 / BSD userland compatible (macOS).

MAX_BLOCKS=5

input="$(cat)"
cwd="$(printf '%s' "$input" | jq -r '.cwd // empty' 2>/dev/null)"
[ -n "$cwd" ] || cwd="$PWD"
root="${CLAUDE_PROJECT_DIR:-}"
[ -n "$root" ] || root="$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)"
[ -n "$root" ] || root="$cwd"
cd "$root" 2>/dev/null || exit 0

pt_dir="$root/.product-team"
counter="$pt_dir/.green-attempts"
state="$pt_dir/state.json"
out="$(mktemp "${TMPDIR:-/tmp}/pt-green.XXXXXX")" || exit 0
trap 'rm -f "$out"' EXIT

# run_check <label> <cmd...>: append output to $out; return the command's status.
run_check() {
  local label="$1" rc
  shift
  echo "== $label ==" >>"$out"
  "$@" >>"$out" 2>&1
  rc=$?
  [ "$rc" -eq 0 ] || echo "pt: check failed: $label (exit $rc)" >>"$out"
  return "$rc"
}

pkg_script() { # name -> script text, empty if none
  [ -f package.json ] || return 0
  jq -r --arg n "$1" '.scripts[$n] // empty' package.json 2>/dev/null
}

run_all_checks() {
  local failed=0 t
  if [ -f "$pt_dir/checks.sh" ]; then
    run_check ".product-team/checks.sh" /bin/bash "$pt_dir/checks.sh" || failed=1
    return "$failed"
  fi
  if [ -f package.json ] && ! jq -e . package.json >/dev/null 2>&1; then
    echo "pt: package.json is not valid JSON" >>"$out"
    return 1
  fi
  [ -n "$(pkg_script lint)" ] && { run_check "npm run lint" npm run -s lint || failed=1; }
  if [ -n "$(pkg_script typecheck)" ]; then
    run_check "npm run typecheck" npm run -s typecheck || failed=1
  elif [ -f tsconfig.json ]; then
    run_check "tsc --noEmit (tsconfig.json present; needs typescript installed locally)" \
      npx --no-install tsc --noEmit || failed=1
  fi
  t="$(pkg_script test)"
  case "$t" in
    "") ;;
    *"no test specified"*) ;;
    *) run_check "npm test" npm test -s || failed=1 ;;
  esac
  return "$failed"
}

set_green_false() {
  mkdir -p "$pt_dir"
  local tmp
  tmp="$(mktemp "$pt_dir/.state.XXXXXX")" || return 0
  if [ -s "$state" ] && jq '.green = false' "$state" >"$tmp" 2>/dev/null; then
    mv "$tmp" "$state"
  elif jq -n '{green: false}' >"$tmp"; then
    mv "$tmp" "$state"
  else
    rm -f "$tmp"
  fi
}

prev=0
[ -f "$counter" ] && prev="$(cat "$counter" 2>/dev/null)"
case "$prev" in '' | *[!0-9]*) prev=0 ;; esac

if run_all_checks; then
  mkdir -p "$pt_dir" 2>/dev/null && echo 0 >"$counter"
  exit 0
fi

if [ "$prev" -ge "$MAX_BLOCKS" ]; then
  echo 0 >"$counter"
  set_green_false
  echo "pt: checks still failing after $MAX_BLOCKS blocked stops; allowing stop, recorded green=false in .product-team/state.json" >&2
  exit 0
fi

mkdir -p "$pt_dir" && echo $((prev + 1)) >"$counter"
{
  echo "pt: checks are not green (block $((prev + 1))/$MAX_BLOCKS). Fix these before stopping:"
  tail -n 40 "$out"
} >&2
exit 2
