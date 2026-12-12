#!/usr/bin/env bash
# Tests scripts/pt-integrity.sh (snapshot|verify checksums of protected files).
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
script="$here/../scripts/pt-integrity.sh"
hook="$here/../hooks/protect-paths.sh"

tmp="$(mktmp_space)"
trap 'rm -rf "$tmp"' EXIT
unset PT_PROTECT

# fresh project under a path containing a space
setup() {
  local d
  d="$(mktemp -d "$tmp/Client Site.XXXXXX")"
  mkdir -p "$d/tests/e2e/sub dir" "$d/.product-team" "$d/.github/workflows" "$d/src" "$d/node_modules/x"
  echo "test('a')" >"$d/tests/e2e/a.spec.ts"
  echo "test('b')" >"$d/tests/e2e/sub dir/b c.spec.ts"
  echo "# spec" >"$d/.product-team/spec.md"
  echo "npm test" >"$d/.product-team/checks.sh"
  echo '{"green":false}' >"$d/.product-team/state.json"
  echo "on: push" >"$d/.github/workflows/ci.yml"
  echo "export default {}" >"$d/playwright.config.ts"
  echo "app" >"$d/src/app.js"
  echo "$d"
}

run() { # cmd dir
  OUT="$(/bin/bash "$script" "$1" "$2" 2>&1)"
  RC=$?
}

echo "default list matches protect-paths.sh"
hook_default="$(sed -n "s/^PT_DEFAULT_PROTECT='\(.*\)'$/\1/p" "$hook")"
script_default="$(sed -n "s/^PT_DEFAULT_PROTECT='\(.*\)'$/\1/p" "$script")"
assert_eq "$hook_default" "$script_default" "PT_DEFAULT_PROTECT identical in hook and script"

echo "snapshot then verify"
d="$(setup)"
run snapshot "$d"
assert_eq 0 "$RC" "snapshot exits 0"
snap="$d/.product-team/integrity.sha256"
assert_eq yes "$([ -s "$snap" ] && echo yes)" "integrity.sha256 written"
assert_eq yes "$(grep -q 'tests/e2e/sub dir/b c.spec.ts$' "$snap" && echo yes)" "file with spaces fingerprinted"
assert_eq yes "$(grep -q '\.product-team/spec\.md$' "$snap" && echo yes)" "spec.md fingerprinted"
assert_eq yes "$(grep -q '\.product-team/checks\.sh$' "$snap" && echo yes)" "checks.sh fingerprinted"
assert_eq yes "$(grep -q 'playwright\.config\.ts$' "$snap" && echo yes)" "playwright config fingerprinted"
assert_eq yes "$(grep -q '\.github/workflows/ci\.yml$' "$snap" && echo yes)" "workflow fingerprinted"
assert_eq no "$(grep -q 'state\.json$' "$snap" && echo yes || echo no)" "state.json excluded"
assert_eq no "$(grep -q 'integrity\.sha256$' "$snap" && echo yes || echo no)" "snapshot file excluded"
assert_eq no "$(grep -q 'src/app\.js$' "$snap" && echo yes || echo no)" "unprotected source excluded"
sorted="$(cut -c67- "$snap" | LC_ALL=C sort)"
assert_eq "$sorted" "$(cut -c67- "$snap")" "snapshot sorted by path"
run verify "$d"
assert_eq 0 "$RC" "verify unchanged exits 0"

echo "legit run-time writes do not trip verify"
echo '{"green":true}' >"$d/.product-team/state.json"
echo 3 >"$d/.product-team/.green-attempts"
echo "# report" >"$d/.product-team/report.md"
echo "x" >"$d/src/app.js"
run verify "$d"
assert_eq 0 "$RC" "state/counter/report/source changes ignored"

echo "edit a protected file"
echo "test('a', () => {})" >"$d/tests/e2e/a.spec.ts"
run verify "$d"
assert_eq 1 "$RC" "verify exits 1 after edit"
assert_eq yes "$(printf '%s\n' "$OUT" | grep -q 'changed: tests/e2e/a.spec.ts' && echo yes)" "names the changed file"

echo "edit the spec via bash"
d="$(setup)"
run snapshot "$d"
sed -i '' 's/spec/SPEC/' "$d/.product-team/spec.md"
run verify "$d"
assert_eq 1 "$RC" "spec edit detected"
assert_eq yes "$(printf '%s\n' "$OUT" | grep -q 'changed: .product-team/spec.md' && echo yes)" "names spec.md"

echo "new file under tests/e2e"
d="$(setup)"
run snapshot "$d"
echo "test.skip('x')" >"$d/tests/e2e/new one.spec.ts"
run verify "$d"
assert_eq 1 "$RC" "added file detected"
assert_eq yes "$(printf '%s\n' "$OUT" | grep -q 'added: tests/e2e/new one.spec.ts' && echo yes)" "names the added file"

echo "deleted protected file"
d="$(setup)"
run snapshot "$d"
rm "$d/tests/e2e/sub dir/b c.spec.ts"
run verify "$d"
assert_eq 1 "$RC" "removed file detected"
assert_eq yes "$(printf '%s\n' "$OUT" | grep -q 'removed: tests/e2e/sub dir/b c.spec.ts' && echo yes)" "names the removed file"

echo "PT_PROTECT override honoured"
d="$(setup)"
PT_PROTECT='src/**' run snapshot "$d"
assert_eq yes "$(grep -q 'src/app\.js$' "$d/.product-team/integrity.sha256" && echo yes)" "override list used"
assert_eq no "$(grep -q 'a\.spec\.ts$' "$d/.product-team/integrity.sha256" && echo yes || echo no)" "default list not used"
echo "y" >"$d/src/app.js"
PT_PROTECT='src/**' run verify "$d"
assert_eq 1 "$RC" "override: change detected"

echo "errors"
d="$(setup)"
run verify "$d"
assert_eq 2 "$RC" "verify without snapshot exits 2"
run bogus "$d"
assert_eq 2 "$RC" "unknown command exits 2"
run snapshot "$tmp/does not exist"
assert_eq 2 "$RC" "missing project exits 2"

finish_tests
