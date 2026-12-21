#!/usr/bin/env bash
# Install the browser test kit into a project (run from its root, lead only).
#
# Usage: pt-kit.sh            install missing tools with the project's own
#                             package manager, copy the kit to tests/e2e/pt/
#        pt-kit.sh --pm       only print the package manager
# The kit has its own config and file names (*.pt.mjs), so it neither uses nor
# replaces the project's Playwright config and tests, and Vitest/Jest ignore it.
# bash 3.2 / BSD userland compatible (macOS).
set -u
kit="$(cd "$(dirname "$0")/../kit" && pwd)" || exit 1

if [ -f pnpm-lock.yaml ]; then pm=pnpm
elif [ -f yarn.lock ]; then pm=yarn
elif [ -f bun.lock ] || [ -f bun.lockb ]; then pm=bun
else pm=npm; fi
[ "${1:-}" = --pm ] && { echo "$pm"; exit 0; }
command -v "$pm" >/dev/null 2>&1 || { echo "pt: this project uses $pm, which is not installed" >&2; exit 1; }

[ -f package.json ] || echo '{"private":true}' > package.json
# Keep versions the project already has.
need=""
for p in @playwright/test @axe-core/playwright lighthouse; do
  jq -e --arg p "$p" '(.dependencies[$p] // .devDependencies[$p]) != null' package.json >/dev/null 2>&1 || need="$need $p"
done
if [ -n "$need" ]; then
  # shellcheck disable=SC2086
  case "$pm" in
    npm) npm i -D --silent $need ;;
    pnpm) if [ -f pnpm-workspace.yaml ]; then pnpm add -D -w $need; else pnpm add -D $need; fi ;;
    yarn) yarn add -D $need ;;
    bun) bun add -d $need ;;
  esac > "${TMPDIR:-/tmp}/pt-kit.log" 2>&1 || { echo "pt: $pm could not install:$need" >&2; tail -15 "${TMPDIR:-/tmp}/pt-kit.log" >&2; exit 1; }
fi
npx --no-install playwright install webkit chromium firefox 2>&1 | tail -1
mkdir -p tests/e2e/pt && cp "$kit/pt.config.mjs" "$kit/site.pt.mjs" tests/e2e/pt/ || exit 1
echo "kit ready in tests/e2e/pt ($pm)"
