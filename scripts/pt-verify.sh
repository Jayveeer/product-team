#!/usr/bin/env bash
# Mechanical finish-line checks, so no agent spends tokens on them.
#
# Usage (from the project root, kit installed with pt-kit.sh, site running):
#   pt-verify.sh <base-url> <pages, comma-separated paths> [site|all|baseline]
#     site      the standard kit only (tests/e2e/pt/site.pt.mjs)
#     all       every browser test in tests/e2e/pt, Lighthouse (mobile) per page,
#               lint/types/unit tests, dependency audit, secrets scan (default)
#     baseline  existing sites, before the build: run the kit and the other
#               checks and save what already fails in .product-team/baseline.txt
# With a baseline, a check that already failed before the build prints "known"
# instead of FAIL (Lighthouse: only while no score is more than 5 points lower).
# A known browser test can hide a new problem of the same kind on the same page,
# so its details are still printed.
# Logs: ${TMPDIR:-/tmp}/pt-verify-<cksum of the project path>/.
# Prints one "pass|FAIL|known|skip <check>: <detail>" line each. Exit 0 only when
# no FAIL (baseline: exit 0 once the checks ran).
# bash 3.2 / BSD userland compatible (macOS).
set -u
[ $# -ge 2 ] || { echo "usage: pt-verify.sh <base-url> </,/a,/b> [site|all|baseline]" >&2; exit 2; }
base="${1%/}"; pages="$2"; mode="${3:-all}"
case "$mode" in site|all|baseline) ;; *) echo "pt-verify: mode must be site, all or baseline" >&2; exit 2 ;; esac
here="$(cd "$(dirname "$0")" && pwd)"
logs="${TMPDIR:-/tmp}"; logs="${logs%/}/pt-verify-$(pwd -P | cksum | cut -d' ' -f1)"
rm -rf "$logs"; mkdir -p "$logs" || exit 2
known=.product-team/baseline.txt
new="$logs/baseline.txt"; : > "$new"
fails=0
say() { echo "$1 $2: $3"; if [ "$1" = FAIL ]; then fails=$((fails + 1)); fi; }
# problem <key> <check> <detail>: FAIL, or "known" when the baseline has the key.
problem() {
  if [ "$mode" = baseline ]; then echo "$1" >> "$new"; echo "known $2: $3"
  elif [ -f "$known" ] && grep -qxF -- "$1" "$known"; then say known "$2" "$3 (already failed before the build)"
  else say FAIL "$2" "$3"; fi
}

curl -s -o /dev/null --max-time 10 "$base/" || { say FAIL site "no answer at $base"; exit 1; }
[ -f tests/e2e/pt/pt.config.mjs ] || { say FAIL kit "tests/e2e/pt/pt.config.mjs is missing: run pt-kit.sh"; exit 1; }

# --- browser tests ---
set -- ; [ "$mode" = all ] || set -- site.pt.mjs
PT_BASE_URL="$base" PT_PAGES="$pages" PLAYWRIGHT_JSON_OUTPUT_NAME="$logs/browser.json" \
  npx playwright test -c tests/e2e/pt/pt.config.mjs "$@" --reporter=line,json > "$logs/browser.log" 2>&1
rc=$?
# One "test|<engine>|<title>" line per failing test.
jq -r '[.. | objects | select(has("tests") and has("title"))] | .[] | .title as $t | .tests[]
  | select(.status == "unexpected") | "test|\(.projectName)|\($t)"' "$logs/browser.json" 2>/dev/null | sort -u > "$logs/failed.txt"
if [ "$rc" = 0 ]; then
  say pass browser-tests "$(grep -Eo '[0-9]+ passed' "$logs/browser.log" | tail -1)"
else
  if [ -s "$logs/failed.txt" ]; then
    while IFS= read -r k; do problem "$k" browser-test "$(printf '%s' "${k#test|}" | sed 's/|/: /')"; done < "$logs/failed.txt"
  else
    say FAIL browser-tests "did not run, see $logs/browser.log"
  fi
  echo "details ($logs/browser.log):"
  grep -E '^ +[0-9]+\) |^ +Error: |^ +[0-9]+ (failed|passed)|^\+ ' "$logs/browser.log" | sort | uniq -c | sort -rn | head -40
fi

if [ "$mode" != site ]; then
  # --- Lighthouse ---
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
    s="${s:-0 0 0 0}"
    old=""; [ -f "$known" ] && [ "$mode" = all ] && old="$(grep -F "lighthouse|$p|" "$known" | head -1 | cut -d'|' -f3)"
    # shellcheck disable=SC2086
    set -- $s 90 95 95 90 ${old:-100 100 100 100}
    if [ "$1" -ge 90 ] && [ "$2" -ge 95 ] && [ "$3" -ge 95 ] && [ "$4" -ge 90 ]; then say pass "lighthouse $p" "$s"
    elif [ "$mode" = baseline ]; then problem "lighthouse|$p|$s" "lighthouse $p" "$s"
    else
      worse=0; i=0
      for v in "$1" "$2" "$3" "$4"; do
        i=$((i + 1)); eval "want=\${$((i + 4))}; was=\${$((i + 8))}"
        # below the target, and either fine before or clearly lower than before
        [ "$v" -ge "$want" ] || { [ "$was" -lt "$want" ] && [ "$v" -ge $((was - 5)) ]; } || worse=1
      done
      if [ -n "$old" ] && [ "$worse" = 0 ]; then say known "lighthouse $p" "$s (before the build: $old)"
      else say FAIL "lighthouse $p" "$s (need 90 95 95 90${old:+; before the build: $old})"; fi
    fi
  done

  # --- code checks ---
  check() { # key command...
    local k="$1"; shift
    ran=1
    if CI=1 "$@" > "$logs/$k.log" 2>&1; then say pass "$k" ok; else problem "check|$k" "$k" "see $logs/$k.log"; fi
  }
  script() { jq -r --arg t "$1" '.scripts[$t] // empty' package.json 2>/dev/null; }
  ran=0
  if [ -f .product-team/checks.sh ]; then
    check code-checks bash .product-team/checks.sh
  else
    [ -n "$(script lint)" ] && check lint npm run -s lint
    if [ -n "$(script typecheck)" ]; then check typecheck npm run -s typecheck
    elif [ -f tsconfig.json ]; then check typecheck npx --no-install tsc --noEmit; fi
    case "$(script test)" in "" | *"no test specified"*) ;; *) check test npm run -s test ;; esac
    [ "$ran" = 1 ] || say skip code-checks "no lint, typecheck or test script"
  fi

  # --- dependency audit, with the project's own package manager ---
  pm="$(bash "$here/pt-kit.sh" --pm)"
  audit=""
  case "$pm" in
    npm) [ -f package-lock.json ] && audit="npm audit --omit=dev --audit-level=high" ;;
    pnpm) audit="pnpm audit --prod --audit-level high" ;;
    yarn) case "$(yarn --version 2>/dev/null)" in
        1.*) audit="yarn audit --groups dependencies --level high" ;;
        ?*) audit="yarn npm audit --environment production --severity high" ;;
      esac ;;
    bun) audit="bun audit --prod --audit-level=high" ;;
  esac
  if [ -z "$audit" ]; then say skip audit "no lock file"
  else
    # shellcheck disable=SC2086
    $audit > "$logs/audit.log" 2>&1; rc=$?
    # yarn 1 exits with a bit mask: 8 = high, 16 = critical
    case "$audit" in "yarn audit"*) [ "$rc" -lt 32 ] && [ $((rc & 24)) = 0 ] && rc=0 ;; esac
    if [ "$rc" = 0 ]; then say pass audit "no high or critical in shipped packages"
    else problem "audit" audit "see $logs/audit.log"; fi
  fi

  # --- secrets: real key shapes only, so a slug like /blog/risk-assessment-... passes ---
  hits="$(git grep -lIE --untracked -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'AKIA[0-9A-Z]{16}' \
    -e '(sk|rk)_live_[0-9A-Za-z]{16,}' -e '(^|[^A-Za-z0-9_-])sk-(proj-|svcacct-|admin-|ant-[a-z0-9]+-)[A-Za-z0-9_-]{20,}' \
    -e '(^|[^A-Za-z0-9_-])sk-[A-Za-z0-9]{32,}' -e 'gh[pousr]_[A-Za-z0-9]{36}' \
    -- . ':!package-lock.json' ':!pnpm-lock.yaml' ':!yarn.lock'; git ls-files | grep -E '(^|/)\.env($|\.)' | grep -v '\.example$')"
  if [ -z "$hits" ]; then say pass secrets none
  else
    while IFS= read -r f; do problem "secrets|$f" secrets "$f"; done <<EOT
$hits
EOT
  fi
fi

if [ "$mode" = baseline ]; then
  mkdir -p .product-team && cp "$new" "$known" && echo "saved $(wc -l < "$known" | tr -d ' ') existing problem(s) in $known"
  exit "$fails"
fi
[ "$fails" -eq 0 ]
