#!/usr/bin/env bash
# Mechanical finish-line checks, so no agent spends tokens on them.
#
# Usage (from the project root, site running):
#   pt-verify.sh <base-url> <pages, comma-separated paths> [site|all]
#     site  the standard kit only (tests/e2e/site.spec.ts)
#     all   every browser test, Lighthouse (mobile) per page, unit tests,
#           dependency audit and a secrets scan (default)
# Logs: ${TMPDIR:-/tmp}/pt-verify-<cksum of the project path>/.
# Prints one "pass|FAIL|skip <check>: <detail>" line each. Exit 0 only when no FAIL.
# bash 3.2 / BSD userland compatible (macOS).
set -u
[ $# -ge 2 ] || { echo "usage: pt-verify.sh <base-url> </,/a,/b> [site|all]" >&2; exit 2; }
base="${1%/}"; pages="$2"; mode="${3:-all}"
case "$mode" in site|all) ;; *) echo "pt-verify: mode must be site or all" >&2; exit 2 ;; esac
logs="${TMPDIR:-/tmp}"; logs="${logs%/}/pt-verify-$(pwd -P | cksum | cut -d' ' -f1)"
rm -rf "$logs"; mkdir -p "$logs" || exit 2
fails=0
say() { echo "$1 $2: $3"; if [ "$1" = FAIL ]; then fails=$((fails + 1)); fi; }

curl -s -o /dev/null --max-time 10 "$base/" || { say FAIL site "no answer at $base"; exit 1; }

set -- ; [ "$mode" = site ] && set -- site.spec.ts
if PT_BASE_URL="$base" PT_PAGES="$pages" npx playwright test "$@" --reporter=line > "$logs/browser.log" 2>&1; then
  say pass browser-tests "$(grep -Eo '[0-9]+ passed' "$logs/browser.log" | tail -1)"
else
  say FAIL browser-tests "see $logs/browser.log"
  grep -E '^ +[0-9]+\) |^ +Error: |^ +[0-9]+ (failed|passed)|^\+ ' "$logs/browser.log" | sort | uniq -c | sort -rn | head -40
fi

if [ "$mode" = all ]; then
  if [ -z "${CHROME_PATH:-}" ] && [ ! -d "/Applications/Google Chrome.app" ]; then
    CHROME_PATH="$(node -e "console.log(require('@playwright/test').chromium.executablePath())")"; export CHROME_PATH
  fi
  n=0
  for p in $(printf '%s' "$pages" | tr ',' ' '); do
    n=$((n + 1)); out="$logs/lh-$n.json"
    npx lighthouse "$base$p" --no-enable-error-reporting --form-factor=mobile \
      --only-categories=performance,accessibility,best-practices,seo \
      --output=json --output-path="$out" --quiet --chrome-flags="--headless=new" > "$logs/lh-$n.log" 2>&1
    s="$(jq -r '[.categories.performance, .categories.accessibility, .categories["best-practices"], .categories.seo] | map(if .score == null then 0 else (.score * 100 | round) end) | join(" ")' "$out" 2>/dev/null)"
    # shellcheck disable=SC2086
    set -- ${s:-0 0 0 0}
    if [ "$1" -ge 90 ] && [ "$2" -ge 95 ] && [ "$3" -ge 95 ] && [ "$4" -ge 90 ]; then say pass "lighthouse $p" "$s"
    else say FAIL "lighthouse $p" "${s:-no result} (need 90 95 95 90)"; fi
  done

  if [ -f .product-team/checks.sh ]; then
    if bash .product-team/checks.sh > "$logs/unit.log" 2>&1; then say pass code-checks ok; else say FAIL code-checks "see $logs/unit.log"; fi
  else
    ran=0
    for t in lint typecheck test; do
      jq -e --arg t "$t" '.scripts[$t] // empty' package.json > /dev/null 2>&1 || continue
      ran=1
      if CI=1 npm run -s "$t" > "$logs/$t.log" 2>&1; then say pass "npm $t" ok; else say FAIL "npm $t" "see $logs/$t.log"; fi
    done
    [ "$ran" = 1 ] || say skip code-checks "no lint, typecheck or test script"
  fi

  if [ -f package-lock.json ]; then
    if npm audit --omit=dev --audit-level=high > "$logs/audit.log" 2>&1; then say pass audit "no high or critical in shipped packages"
    else say FAIL audit "see $logs/audit.log"; fi
  else say skip audit "no package-lock.json"; fi

  hits="$(git grep -lIE --untracked -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'AKIA[0-9A-Z]{16}' \
    -e '(sk|rk)_live_[0-9A-Za-z]{16,}' -e 'sk-[A-Za-z0-9_-]{20,}' -e 'gh[pousr]_[A-Za-z0-9]{36}' \
    -- . ':!package-lock.json'; git ls-files | grep -E '(^|/)\.env($|\.)' | grep -v '\.example$')"
  if [ -z "$hits" ]; then say pass secrets none; else say FAIL secrets "$(printf '%s' "$hits" | tr '\n' ' ')"; fi
fi
[ "$fails" -eq 0 ]
