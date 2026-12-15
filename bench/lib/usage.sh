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
# NA when there are no calls, when the last call of some session has no
# result event (killed, crashed), or when that result lacks total_cost_usd or
# modelUsage: its use is unknown. A cumulative value that went down within a
# session is replaced by the session max (warning on stderr).

usage_call_line() { # call-file n -> "n<TAB>sid<TAB>has<TAB>last_cost<TAB>last_tok<TAB>max_cost<TAB>max_tok"
  # last_* are "-" when that field is missing from the call's last result
  /usr/bin/jq -R -r -s --arg n "$2" '
    def toks: if (.modelUsage | type) == "object"
              then [.modelUsage[] | objects |
                    ((.inputTokens // 0) + (.outputTokens // 0) + (.cacheReadInputTokens // 0) + (.cacheCreationInputTokens // 0))] | add // 0
              else null end;
    def cost: if (.total_cost_usd | type) == "number" then .total_cost_usd else null end;
    [split("\n")[] | fromjson? | objects] as $e
    | [$e[] | select(.type == "result")] as $rs
    | ($rs | last) as $r
    | ([$e[] | .session_id? // empty | strings] | first) as $first
    | (($r.session_id? // empty) // $first // ("call-" + $n)) as $sid
    | if $r == null then [$n, $sid, "0", "-", "-", "0", "0"]
      else [$n, $sid, "1",
            (($r | cost) // "-" | tostring), (($r | toks) // "-" | tostring),
            ([$rs[] | cost | numbers] | max // 0 | tostring),
            ([$rs[] | toks | numbers] | max // 0 | tostring)]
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
    [ -n "$line" ] || line="$n	call-$n	0	-	-	0	0"
    lines="$lines$line
"
  done
  [ -n "$lines" ] || { echo "NA NA"; return 0; }
  # per session: the last call's last result; a cumulative value cannot go
  # down, so if it did, the session's max is used and a warning is logged
  printf '%s' "$lines" | sort -t '	' -k1,1n | awk -F '\t' '
    { last[$2] = NR; has[$2] = $3; lc[$2] = $4; lt[$2] = $5
      if ($3 == 1) { if (!($2 in mc) || $6 + 0 > mc[$2]) mc[$2] = $6 + 0
                     if (!($2 in mt) || $7 + 0 > mt[$2]) mt[$2] = $7 + 0 } }
    END {
      c = 0; t = 0
      for (s in last) {
        if (has[s] != 1 || lc[s] == "-" || lt[s] == "-") { print "NA NA"; exit }
        vc = lc[s] + 0; vt = lt[s] + 0
        if (vc < mc[s]) { printf "usage.sh: warning: session %s cost went down (%s < max %s); using the max\n", s, vc, mc[s] > "/dev/stderr"; vc = mc[s] }
        if (vt < mt[s]) { printf "usage.sh: warning: session %s tokens went down (%.0f < max %.0f); using the max\n", s, vt, mt[s] > "/dev/stderr"; vt = mt[s] }
        c += vc; t += vt
      }
      printf "%.10g %.0f\n", c, t
    }'
}
