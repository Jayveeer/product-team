#!/usr/bin/env bash
# Tests scripts/pt-bench-guard.sh: PT_BENCH_AUTO_APPROVE=1 is honoured only for
# projects physically inside $HOME/product-team/bench/results/.
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
script="$here/../scripts/pt-bench-guard.sh"

tmp="$(mktmp_space)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home dir"
results="$HOME/product-team/bench/results"
mkdir -p "$results/run 1/cafe site" "$HOME/Client Sites/Foo" "$HOME/product-team/bench/results-evil/x"
unset CLAUDE_PROJECT_DIR

run() { # dir [env value]
  OUT="$(cd "$1" && PT_BENCH_AUTO_APPROVE="${2-}" /bin/bash "$script" 2>&1)"
  RC=$?
}

echo "auto-approve inside bench/results"
run "$results/run 1/cafe site" 1
assert_eq 0 "$RC" "inside results (path with spaces) exits 0"
assert_eq yes "$(printf '%s' "$OUT" | grep -q 'auto-approve on' && echo yes)" "says auto-approve on"

echo "auto-approve refused outside"
run "$HOME/Client Sites/Foo" 1
assert_eq 1 "$RC" "client site exits 1"
assert_eq "pt: auto-approve is only allowed for benchmark runs" "$OUT" "refusal message"
run "$results" 1
assert_eq 1 "$RC" "results dir itself is not a run dir"
run "$HOME/product-team/bench/results-evil/x" 1
assert_eq 1 "$RC" "sibling with results prefix exits 1"
run "$tmp" 1
assert_eq 1 "$RC" "temp dir exits 1"

echo "symlinks: judged by the physical path"
ln -s "$results/run 1/cafe site" "$HOME/Client Sites/link-in"
run "$HOME/Client Sites/link-in" 1
assert_eq 0 "$RC" "physical path inside results is allowed via a link"
ln -s "$HOME/Client Sites/Foo" "$results/escape"
run "$results/escape" 1
assert_eq 1 "$RC" "link in results pointing at a client dir exits 1"

echo "explicit project argument and CLAUDE_PROJECT_DIR"
OUT="$(cd "$results/run 1/cafe site" && PT_BENCH_AUTO_APPROVE=1 /bin/bash "$script" "$HOME/Client Sites/Foo" 2>&1)"
assert_eq 1 "$?" "argument wins over cwd"
OUT="$(cd "$results/run 1/cafe site" && CLAUDE_PROJECT_DIR="$HOME/Client Sites/Foo" PT_BENCH_AUTO_APPROVE=1 /bin/bash "$script" 2>&1)"
assert_eq 1 "$?" "CLAUDE_PROJECT_DIR wins over cwd"
OUT="$(PT_BENCH_AUTO_APPROVE=1 /bin/bash "$script" "$tmp/no such dir" 2>&1)"
assert_eq 1 "$?" "missing project dir exits 1"

echo "no results dir at all"
mv "$results" "$results.gone"
run "$results.gone/run 1/cafe site" 1
assert_eq 1 "$RC" "missing bench/results exits 1"
mv "$results.gone" "$results"

echo "not requested"
run "$HOME/Client Sites/Foo" ""
assert_eq 3 "$RC" "unset exits 3 (gates ask the user)"
run "$results/run 1/cafe site" yes
assert_eq 3 "$RC" "value other than 1 is not a request"

finish_tests
