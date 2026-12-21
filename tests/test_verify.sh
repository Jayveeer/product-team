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
for f in playwright.config.ts site.spec.ts; do
  assert_eq yes "$([ -s "$here/../kit/$f" ] && echo yes)" "kit/$f exists"
done
# a linted pt-tester must keep its source-reading block
mkdir a && sed "s/PT_DENY_READ='[^']*' //" "$here/../agents/pt-tester.md" > a/pt-tester.md
assert_exit 1 bash "$here/../scripts/lint-agents.sh" a
finish_tests
