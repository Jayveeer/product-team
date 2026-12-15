#!/bin/bash
# Usage: bench/lib/recompute-meta.sh <bench-dir>
#
# Rewrites cost_usd and tokens in <bench-dir>/run.meta with the per-session rule
# in lib/usage.sh (claude's result events are cumulative per session, so a
# resumed or continued session must not be summed twice). Other fields are
# kept. The values it replaces are kept as cost_usd_raw= and tokens_raw= (only
# the first time, so running it again changes nothing).
set -u
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/usage.sh"

dir="${1:-}"
[ -n "$dir" ] && [ -f "$dir/run.meta" ] || { echo "recompute-meta.sh: no run.meta in '${dir}'" >&2; exit 2; }
meta="$dir/run.meta"
# no call streams (hand-made or legacy meta): nothing to recompute from
ls "$dir"/call-*.jsonl >/dev/null 2>&1 || exit 0

set -- $(usage_totals "$dir")
cost="$1" tokens="$2"

field() { tr ' ' '\n' < "$meta" | sed -n "s/^$1=//p" | head -1; }
old_cost="$(field cost_usd)"
old_tokens="$(field tokens)"
has_raw="$(tr ' ' '\n' < "$meta" | grep -c '^cost_usd_raw=')"

out=""
for kv in $(cat "$meta"); do
  case "$kv" in
    cost_usd=*) kv="cost_usd=$cost" ;;
    tokens=*) kv="tokens=$tokens" ;;
  esac
  out="${out:+$out }$kv"
done
case " $out " in *" cost_usd="*) ;; *) out="$out cost_usd=$cost" ;; esac
case " $out " in *" tokens="*) ;; *) out="$out tokens=$tokens" ;; esac
[ "$has_raw" -gt 0 ] || out="$out cost_usd_raw=${old_cost:-NA} tokens_raw=${old_tokens:-NA}"

printf '%s\n' "$out" > "$meta.tmp.$$" && mv "$meta.tmp.$$" "$meta"
