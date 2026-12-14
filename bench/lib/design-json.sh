#!/usr/bin/env bash
# Validate one blind design-judge answer (bench/design-rubric.md).
# Usage: design-json.sh <claude --output-format json file>
# Takes the JSON object in .result (first "{" to last "}", so code fences and a
# stray sentence are tolerated) and checks with jq: exactly 10 items numbered
# 1..10, each score a whole number 0..10, and total == sum of the scores.
# Prints the total and writes the clean judge JSON to <file>.clean.
# Exit 0 valid, 1 invalid.
# bash 3.2 compatible.
set -u
JQ=/usr/bin/jq
f="${1:-}"
[ -f "$f" ] || exit 1
raw="$($JQ -r '.result // empty' "$f" 2>/dev/null)" || exit 1
obj="$(printf '%s' "$raw" | python3 -I -c 'import sys
s = sys.stdin.read(); a = s.find("{"); b = s.rfind("}")
print(s[a:b + 1] if a >= 0 and b > a else "")')"
[ -n "$obj" ] || exit 1
printf '%s' "$obj" | $JQ -e '
  (.items | type) == "array" and (.items | length) == 10
  and ([.items[].n] | sort) == [1,2,3,4,5,6,7,8,9,10]
  and all(.items[]; (.score | type) == "number" and .score == (.score | floor) and .score >= 0 and .score <= 10)
  and (.total | type) == "number" and .total == ([.items[].score] | add)' >/dev/null 2>&1 || exit 1
printf '%s' "$obj" | $JQ -c . > "$f.clean" 2>/dev/null || exit 1
printf '%s' "$obj" | $JQ -r .total
