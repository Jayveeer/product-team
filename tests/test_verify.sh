#!/usr/bin/env bash
# Tests scripts/pt-verify.sh argument handling and the kit files it relies on.
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
v="$here/../scripts/pt-verify.sh"
tmp="$(mktmp_space)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp" || exit 1
assert_exit 2 bash "$v"
assert_exit 2 bash "$v" http://localhost:9 / bogus
out="$(bash "$v" http://127.0.0.1:9 / site 2>&1)"
assert_eq 1 "$?" "no server: exit 1"
assert_eq "FAIL site: no answer at http://127.0.0.1:9" "$out" "no server: says so"
for f in pt.config.mjs site.pt.mjs; do
  assert_eq yes "$([ -s "$here/../kit/$f" ] && echo yes)" "kit/$f exists"
done
# The checks around the browser tests, with stand-ins for npx, npm, curl.
mkdir -p bin site/tests/e2e/pt
cat >bin/npx <<'EOS'
#!/bin/bash
case "$*" in
  *playwright*)
    printf '{"suites":[{"specs":[' >"$PLAYWRIGHT_JSON_OUTPUT_NAME"
    sep=""; for t in $FAKE_FAIL; do printf '%s{"title":"%s","tests":[{"projectName":"webkit","status":"unexpected"}]}' "$sep" "$t"; sep=,; done >>"$PLAYWRIGHT_JSON_OUTPUT_NAME"
    printf ']}]}' >>"$PLAYWRIGHT_JSON_OUTPUT_NAME"
    [ -z "$FAKE_FAIL" ] && echo "  3 passed"; [ -z "$FAKE_FAIL" ] ;;
  *lighthouse*)
    for a in "$@"; do case "$a" in --output-path=*) o="${a#*=}" ;; esac; done
    printf '{"categories":{"performance":{"score":%s},"accessibility":{"score":1},"best-practices":{"score":1},"seo":{"score":1}}}' "${FAKE_PERF:-1}" >"$o" ;;
  *tsc*) echo tsc >>"$TSC_LOG" ;;
esac
EOS
printf '#!/bin/bash\nexit 0\n' >bin/curl
printf '#!/bin/bash\necho "$@" >>"$NPM_LOG"\ncase "$*" in *test*) exit 1 ;; esac\n' >bin/npm
chmod +x bin/*
export NPM_LOG="$tmp/npm.log" TSC_LOG="$tmp/tsc.log" CHROME_PATH=x
cd site && git init -q . && touch tests/e2e/pt/pt.config.mjs
vf() { OUT="$(PATH="$tmp/bin:$PATH" bash "$v" http://localhost:1 / "$1" 2>&1)"; RC=$?; }
has() { case "$OUT" in *"$1"*) assert_eq 1 1 "says: $1" ;; *) assert_eq "*$1*" "$OUT" "says: $1" ;; esac; }
echo '{"scripts":{"test":"echo \"Error: no test specified\" && exit 1"}}' >package.json
mkdir blog && echo '<a href="/blog/task-risk-assessment-for-small-business-owners">x</a><a href="sk-risk-assessment-for-small-business">' >blog/a.html
vf all
assert_eq 0 "$RC" "clean site passes; placeholder test and slugs are no failure ($OUT)"
echo '{}' >tsconfig.json; vf all
assert_eq tsc "$(cat "$TSC_LOG" 2>/dev/null)" "tsconfig without a typecheck script runs tsc"
echo 'k="sk-proj-abcdefghijklmnopqrstuvwxyz123456"' >blog/key.js; vf all
assert_eq 1 "$RC" "a real key shape fails"; has "FAIL secrets: blog/key.js"
rm blog/key.js
echo '{"scripts":{"test":"vitest"}}' >package.json
FAKE_FAIL="old-bug" FAKE_PERF=0.7 vf baseline
assert_eq 0 "$RC" "baseline exits 0 ($OUT)"
FAKE_FAIL="old-bug" FAKE_PERF=0.68 vf all
assert_eq 0 "$RC" "old problems are known, not failures"; has "known browser-test: webkit: old-bug"; has "known lighthouse /: 68"; has "known test"
FAKE_FAIL="old-bug new-bug" FAKE_PERF=0.7 vf all
assert_eq 1 "$RC" "a new failing test fails"; has "FAIL browser-test: webkit: new-bug"
FAKE_FAIL="" FAKE_PERF=0.5 vf all
assert_eq 1 "$RC" "a much lower score fails"; has "FAIL lighthouse"
for f in pnpm-lock.yaml:pnpm yarn.lock:yarn bun.lock:bun; do
  touch "${f%%:*}"; assert_eq "${f#*:}" "$(bash "$here/../scripts/pt-kit.sh" --pm)" "package manager from ${f%%:*}"; rm "${f%%:*}"
done
assert_eq npm "$(bash "$here/../scripts/pt-kit.sh" --pm)" "npm by default"
cd "$tmp" || exit 1

# a linted pt-tester must keep its source-reading block
mkdir a && sed "s/PT_DENY_READ='[^']*' //" "$here/../agents/pt-tester.md" > a/pt-tester.md
assert_exit 1 bash "$here/../scripts/lint-agents.sh" a
finish_tests
