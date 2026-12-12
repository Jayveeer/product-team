#!/usr/bin/env bash
# Minimal test helpers. Source from test files. Failures are counted in
# PT_FAILS; call finish_tests at the end of a test file.
PT_FAILS=0

assert_eq() { # expected actual msg
  if [ "$1" = "$2" ]; then
    echo "  ok   $3"
  else
    echo "  FAIL $3: expected [$1] got [$2]"
    PT_FAILS=$((PT_FAILS + 1))
  fi
}

assert_exit() { # code cmd...
  local want="$1" got
  shift
  "$@" >/dev/null 2>&1
  got=$?
  assert_eq "$want" "$got" "exit code of: $*"
}

# Make a temp dir whose path contains a space; echo it.
mktmp_space() {
  local base
  base="$(mktemp -d "$(dirname "$(mktemp -u)")/pt test.XXXXXX")" || return 1
  echo "$base"
}

finish_tests() {
  [ "$PT_FAILS" -eq 0 ]
}
