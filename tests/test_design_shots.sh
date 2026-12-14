#!/usr/bin/env bash
# Tests scripts/pt-design-shots.cjs (pt-design-reviewer's screenshot + measure tool).
# The full browser run needs a node_modules with @playwright/test and installed
# browsers: set PT_TEST_PLAYWRIGHT_NODE_MODULES=<dir>/node_modules to run it;
# otherwise only the usage and no-playwright paths are tested.
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
script="$here/../scripts/pt-design-shots.cjs"

tmp="$(mktmp_space)"
trap 'rm -rf "$tmp"; [ -n "$srv" ] && kill "$srv" 2>/dev/null' EXIT
srv=""

echo "script exists and parses"
assert_eq yes "$([ -f "$script" ] && echo yes)" "scripts/pt-design-shots.cjs exists"
assert_exit 0 node --check "$script"

echo "usage errors"
out="$(cd "$tmp" && node "$script" 2>&1)"; rc=$?
assert_eq 2 "$rc" "no args: exit 2"
case "$out" in *usage:*) assert_eq 1 1 "no args: prints usage" ;; *) assert_eq "*usage:*" "$out" "no args: prints usage" ;; esac
out="$(cd "$tmp" && node "$script" --base http://localhost:1 --out "$tmp/o" 2>&1)"; rc=$?
assert_eq 2 "$rc" "no --pages: exit 2"
out="$(cd "$tmp" && node "$script" --base http://localhost:1 --out "$tmp/o" --pages /,/x --widths 375,abc 2>&1)"; rc=$?
assert_eq 2 "$rc" "bad --widths: exit 2"

echo "no playwright in the project"
mkdir -p "$tmp/empty proj"
out="$(cd "$tmp/empty proj" && node "$script" --base http://localhost:1 --out "$tmp/o" --pages / 2>&1)"; rc=$?
assert_eq 2 "$rc" "no @playwright/test: exit 2"
case "$out" in *"@playwright/test"*) assert_eq 1 1 "names @playwright/test" ;; *) assert_eq "*@playwright/test*" "$out" "names @playwright/test" ;; esac

if [ -n "$PT_TEST_PLAYWRIGHT_NODE_MODULES" ] && [ -d "$PT_TEST_PLAYWRIGHT_NODE_MODULES/@playwright/test" ]; then
  echo "full run against a fixture site"
  proj="$tmp/site proj"
  mkdir -p "$proj"
  cp "$here/fixtures/proj-design/index.html" "$proj/"
  ln -s "$PT_TEST_PLAYWRIGHT_NODE_MODULES" "$proj/node_modules"
  port=$((20000 + $$ % 20000))
  (cd "$proj" && exec python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1) &
  srv=$!
  i=0
  until curl -s -o /dev/null "http://127.0.0.1:$port/" || [ "$i" -ge 50 ]; do i=$((i + 1)); perl -e 'select(undef,undef,undef,0.1)'; done
  out_dir=".product-team/design-review/phase-1-round-1"
  out="$(cd "$proj" && node "$script" --base "http://127.0.0.1:$port" --out "$out_dir" --pages home --engines webkit,chromium --widths 375,1440 2>&1)"; rc=$?
  assert_eq 0 "$rc" "full run exits 0 ($out)"
  d="$proj/$out_dir"
  for f in home-webkit-375.png home-webkit-1440.png home-chromium-375.png home-webkit-375-hover.png \
    home-webkit-375-focus.png home-webkit-375-error.png metrics.json; do
    assert_eq yes "$([ -s "$d/$f" ] && echo yes)" "wrote $f"
  done
  m="$d/metrics.json"
  assert_eq true "$(jq '[.[] | select(.page=="/" and .engine=="webkit" and .width==375)][0].overflowX' "$m")" "overflow detected at 375"
  assert_eq true "$(jq '[.[] | select(.engine=="webkit" and .width==375)][0].smallTargets | map(.selector) | any(test("button\\.tiny"))' "$m")" "20px button listed as small target"
  assert_eq false "$(jq '[.[] | select(.engine=="webkit" and .width==375)][0].smallTargets | map(.selector) | any(test("big"))' "$m")" "44px targets not listed"
  assert_eq true "$(jq '[.[] | select(.engine=="chromium" and .width==375)][0].focus | map(select(.visible==false)) | map(.selector) | any(test("nofocus"))' "$m")" "outline:none element flagged as invisible focus"
  assert_eq true "$(jq 'all(.[]; .blockedRequests | type == "array")' "$m")" "non-GET requests recorded as blocked (array per page)"
  sel375() { jq "[.[] | select(.engine==\"$1\" and .width==375)][0].smallTargets | map(.selector) | any(test(\"$2\"))" "$m"; }
  for e in webkit chromium; do
    assert_eq false "$(sel375 $e 'skip')" "$e: off-screen skip link not a small target"
    assert_eq false "$(sel375 $e 'a\\.inline')" "$e: inline text link exempt (WCAG 2.5.8)"
    assert_eq false "$(sel375 $e 'sr-only')" "$e: visually hidden checkbox exempt"
    assert_eq true "$(sel375 $e 'button\\.tiny')" "$e: tiny button still listed"
    assert_eq true "$(sel375 $e 'label\\.tinylabel')" "$e: hidden radio judged by its small label"
    assert_eq false "$(sel375 $e 'label\\.choice')" "$e: hidden checkbox's 44px label passes"
    assert_eq true "$(jq "[.[] | select(.engine==\"$e\" and .width==375)][0].focus | map(select(.selector | test(\"ring\"))) | .[0].visible" "$m")" "$e: box-shadow focus ring counts as visible"
    assert_eq true "$(jq "[.[] | select(.engine==\"$e\" and .width==375)][0].hovered != null" "$m")" "$e: hovered an in-viewport element (not the skip link)"
    assert_eq false "$(jq "[.[] | select(.engine==\"$e\" and .width==375)][0].hovered | test(\"skip\")" "$m")" "$e: skip link not hovered"
    assert_eq true "$(jq "[.[] | select(.engine==\"$e\" and .width==375)][0].errorState" "$m")" "$e: error state rendered before the screenshot"
  done
  assert_eq 16 "$(jq '[.[] | select(.width==375)][0].bodyFontPx' "$m")" "body font size measured"
else
  echo "  skip full run (set PT_TEST_PLAYWRIGHT_NODE_MODULES)"
fi

finish_tests
