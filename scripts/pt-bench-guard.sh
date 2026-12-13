#!/usr/bin/env bash
# Decide whether /product-team may auto-approve its two gates (benchmark runs).
#
# Usage: pt-bench-guard.sh [project-root]
#        project-root defaults to $CLAUDE_PROJECT_DIR, else the current dir.
# Exit:  0 PT_BENCH_AUTO_APPROVE=1 and the project root resolves physically
#          (symlinks followed) to a directory strictly inside
#          $HOME/pt-bench-runs/ (benchmark run dirs live outside the repo,
#          see bench/run.sh): gates are auto-approved
#          ("bench-auto"). Prints "pt: bench auto-approve on: <root>".
#        1 PT_BENCH_AUTO_APPROVE=1 anywhere else (or the root or pt-bench-runs
#          cannot be resolved): the lead stops the run. Prints
#          "pt: auto-approve is only allowed for benchmark runs" on stderr.
#        3 PT_BENCH_AUTO_APPROVE is not "1": not requested; gates ask the user.
# bash 3.2 / BSD userland compatible (macOS).

refuse() { echo "pt: auto-approve is only allowed for benchmark runs" >&2; exit 1; }

if [ "${PT_BENCH_AUTO_APPROVE:-}" != 1 ]; then
  echo "pt: bench auto-approve off; gates ask the user"
  exit 3
fi

proj="${1:-${CLAUDE_PROJECT_DIR:-$PWD}}"
root="$(cd "$proj" 2>/dev/null && pwd -P)" || refuse
results="$(cd "$HOME/pt-bench-runs" 2>/dev/null && pwd -P)" || refuse

case "$root/" in
  "$results"/?*/) echo "pt: bench auto-approve on: $root"; exit 0 ;;
  *) refuse ;;
esac
