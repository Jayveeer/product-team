#!/usr/bin/env bash
# Runs every tests/test_*.sh and tests/bench_test.sh, up to PT_TEST_JOBS
# (default 4) at once; prints PASS/FAIL per file; non-zero on any failure.
# With arguments, runs only those files: tests/run.sh tests/test_install.sh
here="$(cd "$(dirname "$0")" && pwd)"
logs="$(mktemp -d "${TMPDIR:-/tmp}/pt-tests.XXXXXX")" || exit 1
trap 'rm -rf "$logs"' EXIT
[ "$#" -gt 0 ] || set -- "$here"/test_*.sh "$here"/bench_test.sh

printf '%s\0' "$@" | LOGS="$logs" xargs -0 -n 1 -P "${PT_TEST_JOBS:-4}" /bin/bash -c '
  name="$(basename "$1")"
  if /bin/bash "$1" > "$LOGS/$name.log" 2>&1; then
    echo "PASS $name"
    : > "$LOGS/$name.pass"
  else
    echo "FAIL $name"
    sed "s/^/    /" "$LOGS/$name.log"
  fi
' _

passed="$(find "$logs" -name '*.pass' | wc -l | tr -d ' ')"
echo "$passed/$# passed"
[ "$passed" -eq "$#" ]
