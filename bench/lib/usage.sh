# Cost and token totals for a benchmark run (source it). bash 3.2 / BSD userland.
#
#   usage_totals <bench-dir> [max-call-n]   prints "<cost_usd> <tokens>" or "NA NA"
#
# claude's result event is cumulative per session: a `--resume` (or a
# `--continue` that keeps the session id) reports the session's whole cost and
# token use so far, not just that call's. So per session_id we take the LAST
# result event of the LAST call of that session, and sum those across distinct
# sessions. tokens = input + output + cacheRead + cacheCreation, summed over the
# models in modelUsage.
#
# A call's session is its last result event's session_id, else the first
# session_id seen in the call, else the call is its own session. The totals are
# NA when there are no calls or when the last call of some session has no
# result event (killed, crashed): its use is unknown.

usage_call_line() { # call-file n -> "n<TAB>sid<TAB>has_result<TAB>cost<TAB>tokens"
  /usr/bin/jq -R -r -s --arg n "$2" '
    [split("\n")[] | fromjson? | objects] as $e
    | ([$e[] | select(.type == "result")] | last) as $r
    | ([$e[] | .session_id? // empty | strings] | first) as $first
    | (($r.session_id? // empty) // $first // ("call-" + $n)) as $sid
    | if $r == null then [$n, $sid, "0", "0", "0"]
      else [$n, $sid, "1", (($r.total_cost_usd // 0) | tostring),
            ([($r.modelUsage // {}) | .[] | objects |
              ((.inputTokens // 0) + (.outputTokens // 0) + (.cacheReadInputTokens // 0) + (.cacheCreationInputTokens // 0))]
             | add // 0 | tostring)]
      end | @tsv' "$1" 2>/dev/null
}

usage_totals() {
  local dir="$1" max="${2:-}" f n line lines=""
  for f in "$dir"/call-*.jsonl; do
    [ -e "$f" ] || continue
    n="${f##*/call-}"; n="${n%.jsonl}"
    case "$n" in ''|*[!0-9]*) continue ;; esac
    [ -n "$max" ] && [ "$n" -gt "$max" ] && continue
    line="$(usage_call_line "$f" "$n")"
    [ -n "$line" ] || line="$n	call-$n	0	0	0"
    lines="$lines$line
"
  done
  [ -n "$lines" ] || { echo "NA NA"; return 0; }
  printf '%s' "$lines" | sort -t '	' -k1,1n | awk -F '\t' '
    { last[$2] = NR; has[$2] = $3; cost[$2] = $4; tok[$2] = $5 }
    END {
      c = 0; t = 0
      for (s in last) { if (has[s] != 1) { print "NA NA"; exit } c += cost[s]; t += tok[s] }
      printf "%.10g %.0f\n", c, t
    }'
}
