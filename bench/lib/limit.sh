# Usage-limit helpers for the benchmark (source it). bash 3.2 / BSD userland.
#
#   limit_hit <bench-dir>          true if the last call (highest call-N.jsonl)
#                                  ended on a usage limit: its final result event
#                                  has api_error "usage_limit_reached", or the
#                                  call has a rate_limit_event with status
#                                  "rejected". A bare 429 is not enough (a
#                                  transient rate limit or overload is not a
#                                  usage-limit hit).
#   limit_reset_epoch <bench-dir>  epoch seconds when that limit resets: the
#                                  newest rate_limit_event's resetsAt in that call,
#                                  else its five_hour window resetsAt, else 5 h after
#                                  the limit hit (that call file's mtime) - not
#                                  5 h after "now", which would move on every check.
#   bench_now                      epoch now, or $BENCH_FAKE_NOW (tests).
#   last_call_n <bench-dir>        highest N of call-N.jsonl (0 if none).

bench_now() { echo "${BENCH_FAKE_NOW:-$(date +%s)}"; }

last_call_n() {
  local f n max=0
  for f in "$1"/call-*.jsonl; do
    [ -e "$f" ] || continue
    n="${f##*/call-}"
    n="${n%.jsonl}"
    case "$n" in ''|*[!0-9]*) continue ;; esac
    [ "$n" -gt "$max" ] && max="$n"
  done
  echo "$max"
}

limit_hit() {
  local n
  n="$(last_call_n "$1")"
  [ "$n" -gt 0 ] || return 1
  /usr/bin/jq -R -s -e '[split("\n")[] | fromjson? | objects] as $e
    | (([$e[] | select(.type == "result")] | last | .api_error?) == "usage_limit_reached")
      or ([$e[] | select(.type == "rate_limit_event")
           | (.rate_limit_info.status? // .status?)] | any(. == "rejected"))' \
    "$1/call-$n.jsonl" >/dev/null 2>&1
}

limit_reset_epoch() {
  local n r
  n="$(last_call_n "$1")"
  r=""
  if [ "$n" -gt 0 ]; then
    r="$(/usr/bin/jq -r -s '
      def secs: if type == "number" then (if . > 100000000000 then (. / 1000 | floor) else floor end)
                elif type == "string" then (tonumber? // ((sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601?) // empty))
                else empty end;
      ([.[] | select(.type == "rate_limit_event") | (.rate_limit_info.resetsAt // .resetsAt) | secs] | last)
      // ([.[] | .. | objects | .five_hour? | objects | .resetsAt | secs] | last)
      // ([.[] | .. | objects | select(.rateLimitType? == "five_hour") | .resetsAt | secs] | last)
      // empty' <(/usr/bin/jq -R -c 'fromjson? | objects' "$1/call-$n.jsonl" 2>/dev/null) 2>/dev/null)"
  fi
  if [ -z "$r" ] || [ -n "$(printf '%s' "$r" | tr -d 0-9)" ]; then
    if [ "$n" -gt 0 ]; then r=$(( $(stat -f %m "$1/call-$n.jsonl") + 18000 ))
    else r=$(( $(bench_now) + 18000 )); fi
  fi
  echo "$r"
}
