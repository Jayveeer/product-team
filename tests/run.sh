#!/usr/bin/env bash
# Runs every tests/test_*.sh and tests/bench_test.sh; prints PASS/FAIL per test; non-zero on any failure.
here="$(cd "$(dirname "$0")" && pwd)"
failed=0
count=0
for t in "$here"/test_*.sh "$here"/bench_test.sh; do
  [ -e "$t" ] || continue
  count=$((count + 1))
  name="$(basename "$t")"
  if out="$(bash "$t" 2>&1)"; then
    echo "PASS $name"
  else
    echo "FAIL $name"
    echo "$out" | sed 's/^/    /'
    failed=$((failed + 1))
  fi
done
echo "$((count - failed))/$count passed"
[ "$failed" -eq 0 ]
