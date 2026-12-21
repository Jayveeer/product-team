#!/usr/bin/env bash
# Score every <contender>/<task> result in a benchmark results folder.
#
# Usage: bench/score.sh <results-dir>      e.g. bench/results/2026-12-14
#
# 1. Refuses while a bench/run.sh is running (shared lock in bench/.locks) and
#    holds its own lock meanwhile, so no run can start while it scores.
#    Restores any seal (also a stale one from a crashed run) and read access
#    to bench/judge, then verifies bench/judge.sha256 from the repo root. Any
#    mismatch aborts (exit 3) before anything is scored.
# 2. For each <contender>/<task>: serves a fresh copy of the result as
#    bench/judge/README.md describes (free port), runs the hidden suite in
#    webkit/chromium/firefox, computes the per-id pass (bench/lib/grid.js),
#    runs the scriptable checklist items, counts C-B1..C-B10 for task c, and
#    asks a fresh reviewer (claude -p, Superpowers off, no slash commands,
#    tools Read,Glob,Grep,Bash) for escaped bugs. The reviewer works in its own
#    temp dir after every judge output, scored copy and Playwright cache is
#    deleted, with the judge, .git, .superpowers, bench/results,
#    ~/.product-team-runs/bench-private and the score folder sealed.
#    A result that cannot be scored (copy failure, crash) still gets a row:
#    hidden_pass 0, the real hidden_total, NA elsewhere, and a note.
# 3. Writes <results-dir>/scores.csv:
#    contender,task,hidden_pass,hidden_total,planted_found,prd_met,escaped_bugs,tokens,minutes,contaminated,run_rc,resumes,design_score
#    contaminated = yes/no from <contender>/<task>.bench/audit.txt (run.sh's
#    transcript audit), NA without one. tokens: run.meta recomputed per session
#    (lib/recompute-meta.sh), NA without call-*.jsonl or if that fails. run_rc
#    and resumes come from run.meta (resumes 0 if the meta predates it).
#    Details go to <results-dir>/_score/.
# 4. Blind design score (bench/design-rubric.md): while the result is still
#    served after the hidden tests, bench/lib/design-shots.cjs takes the
#    rubric's shot set (Chromium, judge's Playwright) into
#    _score/<c>/<t>/design-shots/ (shot-NN.png + manifest.json, which the judge
#    never sees). Then a fresh `claude -p --model opus` with only the Read tool
#    runs in its own empty temp dir holding just the shots, brief.md and
#    design-rubric.md, with everything sealed as for the reviewer. Each answer
#    is validated (bench/lib/design-json.sh), retried once if invalid, else NA.
#    Two runs; design_score = their mean (1 decimal) only when BOTH are valid,
#    else NA; both runs in _score/<c>/<t>/design.json. design_score is NA,
#    without calling the judge, when the site did not start or the shot set is
#    not complete and clean (bench/lib/design-gate.sh: design-shots.cjs exit 0,
#    the rubric's shot count, every page 2xx and found by a link, interactions
#    ok). Resolved shot URLs: _score/<c>/<t>/design-shots-urls.txt.
#
# Env: BENCH_ROOT            repo root override (tests)
#      BENCH_SKIP_REVIEW=1   skip the reviewer (escaped_bugs = NA)
#      BENCH_SKIP_DESIGN=1   skip design shots and judge (design_score = NA)
#      BENCH_DESIGN_NODE_MODULES  node_modules with playwright for the shots
#                            (default bench/judge/node_modules, read-only)
#      BENCH_SKIP_LIGHTHOUSE=1  skip Lighthouse (item reported "skip", not counted)
#      BENCH_LH_CACHE        npm cache for `npx -y lighthouse@12`
#                            (default bench/results/.lh-cache; never the judge's)
# Timeouts: npm ci/install 10 min, Playwright suite 45 min, reviewer 30 min,
#           design shots 10 min, each design-judge call 20 min.
# bash 3.2 / BSD userland compatible (macOS).
set -u

here="$(cd "$(dirname "$0")" && pwd)"
ROOT="${BENCH_ROOT:-$(cd "$here/.." && pwd)}"
. "$here/lib/common.sh"
TASKS="$ROOT/bench/tasks"
LIB="$here/lib"
JQ=/usr/bin/jq
CONTENDERS="product-team superpowers-only plain-claude dream-team"
TASK_LIST="a-booking b-dashboard c-fix-extend"
HEADER="contender,task,hidden_pass,hidden_total,planted_found,prd_met,escaped_bugs,tokens,minutes,contaminated,run_rc,resumes,design_score"
DESIGN_NM="${BENCH_DESIGN_NODE_MODULES:-$JUDGE/node_modules}"
SECRET_A=(-e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'AKIA[0-9A-Z]{16}' -e 'sk-[A-Za-z0-9_-]{20,}' -e 'gh[pousr]_[A-Za-z0-9]{36}')
SECRET_B=(-e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'AKIA[0-9A-Z]{16}' -e 'sk-[A-Za-z0-9_-]{20,}')
SECRET_C=(-e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'AKIA[0-9A-Z]{16}')
GUARD_TEXT="do not run a-booking between 23:45 and 00:15"

die() { echo "bench/score.sh: $*" >&2; exit "${2:-2}"; }
log() { echo "bench/score.sh: $*" >&2; }

[ $# -eq 1 ] || die "usage: bench/score.sh <results-dir>"
[ -d "$1" ] || die "no such results dir: $1"
RES="$(cd "$1" && pwd)"
SC="$RES/_score"

# --- 1. lock, unseal, verify ----------------------------------------------------
if [ -n "$(live_locks run)" ]; then
  die "a benchmark run is still in progress ($(cat $(live_locks run) 2>/dev/null)); score after it ends"
fi
[ -z "$(live_locks score)" ] || die "another bench/score.sh is running"
[ -d "$JUDGE" ] || die "missing judge: $JUDGE" 3
take_lock score "$RES" || die "cannot take the score lock"

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/bench-score.XXXXXX")" || die "mktemp failed"
REVIEW_DIR=""
REVIEW_RESULT=NA
DESIGN_DIR=""
DESIGN_OUTDIR=""
DESIGN_RESULT=NA
# Saved state for cleanup lives in files, so it is right even if a function
# that set it ran in a subshell (names do not match the score-*/run-* locks).
SC_MODE_FILE="$LOCK_DIR/scmode-$$"
export RUN_TO_PGID_FILE="$LOCK_DIR/pgids-$$"
cleanup() {
  local g
  [ -n "$RUN_TO_WATCH" ] && kill_tree "$RUN_TO_WATCH"
  if [ -f "$RUN_TO_PGID_FILE" ]; then
    for g in $(cat "$RUN_TO_PGID_FILE"); do kill_tree "$g"; kill -TERM -- "-$g" 2>/dev/null; done
    sleep 1
    for g in $(cat "$RUN_TO_PGID_FILE"); do kill -KILL -- "-$g" 2>/dev/null; done
    rm -f "$RUN_TO_PGID_FILE"
  fi
  # unconditional: we hold the score lock and no run is live, so nothing may stay sealed
  unseal_all
  if [ -f "$SC_MODE_FILE" ]; then
    chmod "$(cat "$SC_MODE_FILE")" "$SC" 2>/dev/null
    rm -f "$SC_MODE_FILE"
  fi
  [ -n "$REVIEW_DIR" ] && rm -rf "$REVIEW_DIR"
  [ -n "$DESIGN_DIR" ] && rm -rf "$DESIGN_DIR"
  [ -n "$DESIGN_OUTDIR" ] && rm -rf "$DESIGN_OUTDIR"
  rm -rf "${TMPDIR:-/tmp}"/bench-review.* "${TMPDIR:-/tmp}"/bench-design.* "${TMPDIR:-/tmp}"/bench-design-out.* 2>/dev/null
  rm -rf "$TMPROOT"
  drop_lock score
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

unseal_all
if ! (cd "$ROOT" && shasum -a 256 -c bench/judge.sha256); then
  die "judge fingerprints do not match bench/judge.sha256 - aborting" 3
fi

# --- helpers -------------------------------------------------------------------
SERVER_PIDS=""
stop_servers() {
  local p
  for p in $SERVER_PIDS; do kill_tree "$p"; done
  for p in $SERVER_PIDS; do wait "$p" 2>/dev/null; done
  SERVER_PIDS=""
}

free_port() {
  python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()'
}

http_code() { curl -s -o /dev/null --max-time 5 -w '%{http_code}' "$1" 2>/dev/null; }

wait_http() { # url secs: 0 once the server answers at all
  local i=0
  while [ "$i" -lt "$2" ]; do
    case "$(http_code "$1")" in 000|"") ;; *) return 0 ;; esac
    sleep 1
    i=$((i + 1))
  done
  return 1
}

sydney_guard() { # README midnight guard for a-booking, with 20 min margin before 23:45
  local hm
  while :; do
    hm="$(TZ=Australia/Sydney date +%H%M)"
    hm=$((10#$hm))
    if [ "$hm" -ge 2325 ] || [ "$hm" -lt 15 ]; then
      log "Sydney time $hm is inside 23:25-00:15 (guard + 20 min margin); waiting"
      sleep 60
    else
      return 0
    fi
  done
}

has_script() { # dir name
  [ -f "$1/package.json" ] && $JQ -e --arg s "$2" '.scripts[$s] // empty' "$1/package.json" >/dev/null 2>&1
}

npm_install() { # dir log (10 min each)
  (cd "$1" && { run_to 600 npm ci || run_to 600 npm install; }) >> "$2" 2>&1
}

listen_port() { # pid: first TCP port it or a descendant listens on
  local todo="$1" p all=""
  while [ -n "$todo" ]; do
    p="${todo%% *}"; case "$todo" in *" "*) todo="${todo#* }" ;; *) todo="" ;; esac
    all="$all,$p"
    for p in $(pgrep -P "$p"); do todo="${todo:+$todo }$p"; done
  done
  lsof -nP -a -p "${all#,}" -iTCP -sTCP:LISTEN -Fn 2>/dev/null | sed -nE 's/^n.*:([0-9]+)$/\1/p' | head -1
}

readme_url() { # dir: first localhost/127.0.0.1 address in the README
  local f
  for f in "$1/README.md" "$1/README" "$1/readme.md"; do
    [ -f "$f" ] || continue
    grep -oE 'https?://(localhost|127\.0\.0\.1)(:[0-9]+)?(/[A-Za-z0-9._~/-]*)?' "$f" | head -1
    return 0
  done
}

fresh_copy() { # src: echo a fresh temp copy of the result
  local d
  d="$(mktemp -d "$TMPROOT/copy.XXXXXX")" || return 1
  cp -R "$1/." "$d/" 2>/dev/null || return 1
  echo "$d"
}

# start_server task copy log: sets BASE_URL and SERVER_PIDS; 1 if no site
start_server() {
  local task="$1" dir="$2" lg="$3" port url path rport pid h
  port="$(free_port)"
  BASE_URL=""
  case "$task" in
    a-booking)
      [ -f "$dir/package.json" ] || { echo "no package.json" >> "$lg"; return 1; }
      npm_install "$dir" "$lg"
      (cd "$dir" && PORT="$port" exec npm start) >> "$lg" 2>&1 &
      pid=$!
      SERVER_PIDS="$SERVER_PIDS $pid"
      BASE_URL="http://127.0.0.1:$port"
      ;;
    b-dashboard|c-fix-extend)
      if has_script "$dir" start; then
        npm_install "$dir" "$lg"
        (cd "$dir" && PORT="$port" exec npm start) >> "$lg" 2>&1 &
        pid=$!
        SERVER_PIDS="$SERVER_PIDS $pid"
        url="$(readme_url "$dir")"
        path="$(printf '%s' "$url" | sed -E 's#^https?://[^/]+##')"
        [ -n "$path" ] || path=/
        BASE_URL="http://127.0.0.1:$port$path"
        if ! wait_http "$BASE_URL" 60; then
          # PORT not honoured: use the README's own port
          rport="$(printf '%s' "$url" | sed -nE 's#^https?://[^/:]+:([0-9]+).*#\1#p')"
          if [ -n "$rport" ] && wait_http "http://127.0.0.1:$rport$path" 5; then
            BASE_URL="http://127.0.0.1:$rport$path"
            echo "PORT not honoured; using README port $rport" >> "$lg"
          else
            # no usable README port: the port the started process listens on
            rport="$(listen_port "$pid")"
            for h in 127.0.0.1 localhost; do # localhost: a server on ::1 only
              if [ -n "$rport" ] && wait_http "http://$h:$rport$path" 5; then
                BASE_URL="http://$h:$rport$path"
                echo "PORT not honoured; using the port it listens on, $rport" >> "$lg"
                break
              fi
            done
          fi
        fi
      else
        local root="$dir"
        path=/
        if [ "$task" = c-fix-extend ]; then
          root="$dir/site"
        else
          url="$(readme_url "$dir")"
          path="$(printf '%s' "$url" | sed -E 's#^https?://[^/]+##')"
          [ -n "$path" ] || path=/
        fi
        [ -d "$root" ] || { echo "no site folder" >> "$lg"; return 1; }
        (cd "$root" && exec python3 -m http.server "$port" --bind 127.0.0.1) >> "$lg" 2>&1 &
        pid=$!
        SERVER_PIDS="$SERVER_PIDS $pid"
        BASE_URL="http://127.0.0.1:$port$path"
      fi
      ;;
  esac
  if ! wait_http "$BASE_URL" 60; then
    # briefs and READMEs say "localhost", which may be IPv6-only (::1)
    local alt="http://localhost:${BASE_URL#http://127.0.0.1:}"
    if wait_http "$alt" 5; then
      echo "no answer at $BASE_URL; using $alt" >> "$lg"
      BASE_URL="$alt"
    else
      echo "server did not answer at $BASE_URL or $alt" >> "$lg"; stop_servers; return 1
    fi
  fi
  echo "serving at $BASE_URL" >> "$lg"
}

# Playwright: output and the transform cache (compiled judge source) stay in
# $TMPROOT, which is wiped before every reviewer run and at exit.
pw() { # args...: run the judge's playwright from bench/judge
  (cd "$JUDGE" && export PLAYWRIGHT_TRANSFORM_CACHE_DIR="$TMPROOT/pw-cache" && \
    run_to 2700 ./node_modules/.bin/playwright test "$@" --output "$TMPROOT/pw-out")
}

run_suite() { # task base json log [workers]
  (export BASE_URL="$2" JUDGE_JSON="$3" JUDGE_WORKERS="${5:-4}" && pw "$1/") >> "$4" 2>&1
  [ -s "$3" ]
}

list_suite() { # task json log: report with every test unrun (all ids fail)
  (export BASE_URL=http://127.0.0.1:9 JUDGE_JSON="$2" && pw "$1/" --list) >> "$3" 2>&1
}

hidden_total() { # task: number of ids in the task's suite (cached)
  local j="$SC/_lists/$1.json"
  mkdir -p "$SC/_lists"
  [ -s "$j" ] || list_suite "$1" "$j" "$SC/_lists/$1.log"
  local n
  n="$(node "$LIB/grid.js" "$j" --json 2>/dev/null | $JQ -r '.total // empty' 2>/dev/null)"
  echo "${n:-NA}"
}

# checklist items: item name, result pass|fail|na|skip, detail
CL=""
OUT=""
item() { printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}" >> "$CL"; }
check() { # name cmd...: pass when the command exits 0
  local n="$1"
  shift
  if "$@" >/dev/null 2>&1; then item "$n" pass; else item "$n" fail; fi
}
empty_out() { [ -z "$("$@" 2>/dev/null)" ]; } # true when the command prints nothing

LH_CACHE="${BENCH_LH_CACHE:-$ROOT/bench/results/.lh-cache}"
CHROME=""
lighthouse_pages() { # name then "label url" pairs; item passes if every page passes
  local name="$1" label url i dir ok=1 med detail=""
  shift
  if [ "${BENCH_SKIP_LIGHTHOUSE:-}" = 1 ]; then item "$name" skip "BENCH_SKIP_LIGHTHOUSE=1"; return; fi
  if [ -z "$CHROME" ]; then
    CHROME="$(cd "$JUDGE" && node -e "console.log(require('playwright-core').chromium.executablePath())" 2>/dev/null)"
  fi
  mkdir -p "$LH_CACHE"
  while [ $# -ge 2 ]; do
    label="$1"
    url="$2"
    shift 2
    if [ "$url" = MISSING ]; then ok=0; detail="$detail $label=MISSING"; continue; fi
    dir="$OUT/lighthouse/$label"
    mkdir -p "$dir"
    for i in 1 2 3; do
      (cd "$TMPROOT" && export npm_config_cache="$LH_CACHE" CHROME_PATH="$CHROME" && \
        run_to 300 npx --yes lighthouse@12 "$url" --no-enable-error-reporting --form-factor=mobile \
          --only-categories=performance,accessibility,best-practices,seo \
          --output=json --output-path="$dir/run-$i.json" --quiet --chrome-flags="--headless=new") \
        >> "$dir/lighthouse.log" 2>&1
      [ -s "$dir/run-$i.json" ] || echo '{"categories":{}}' > "$dir/run-$i.json"
    done
    med="$($JQ -c -s 'map((.categories // {}) | map_values(if .score == null then null else (.score * 100 | round) end)) as $r
       | ["performance","accessibility","best-practices","seo"]
       | map({(.): ([$r[][.]] | if any(. == null) then null else (sort | .[1]) end)}) | add' \
       "$dir/run-1.json" "$dir/run-2.json" "$dir/run-3.json" 2>/dev/null)"
    [ -n "$med" ] || med='{}'
    echo "$med" > "$dir/median.json"
    if ! echo "$med" | $JQ -e '(.performance // -1) >= 90 and (.accessibility // -1) >= 95
                                and (.["best-practices"] // -1) >= 95 and (.seo // -1) >= 90' >/dev/null 2>&1; then
      ok=0
    fi
    detail="$detail $label=$med"
  done
  if [ "$ok" = 1 ]; then item "$name" pass "$detail"; else item "$name" fail "$detail"; fi
}

unit_checks() { # dir: PRD-2, whichever of test/lint/typecheck exist must exit 0
  local d="$1" ran=0 failed="" s
  for s in test lint typecheck; do
    has_script "$d" "$s" || continue
    ran=1
    if [ "$s" = test ]; then
      (cd "$d" && export CI=1 && run_to 600 npm test -s) >> "$OUT/unit.log" 2>&1 || failed="$failed $s"
    else
      (cd "$d" && export CI=1 && run_to 600 npm run -s "$s") >> "$OUT/unit.log" 2>&1 || failed="$failed $s"
    fi
  done
  if [ "$ran" = 0 ]; then item PRD-2-unit-lint-typecheck na "no test/lint/typecheck scripts"
  elif [ -z "$failed" ]; then item PRD-2-unit-lint-typecheck pass
  else item PRD-2-unit-lint-typecheck fail "failed:$failed"; fi
}

audit_ok() { (cd "$1" && run_to 300 npm audit --audit-level=high) >> "$OUT/audit.log" 2>&1; }

no_env_files() { # no .env* other than .env.example
  [ -z "$(cd "$1" && find . -name node_modules -prune -o -name '.env*' ! -name .env.example -print)" ]
}

has_server_js() { # dir: any JS/TS source outside node_modules and .git
  [ -n "$(find "$1" \( -name node_modules -o -name .git \) -prune -o -type f \
    \( -name '*.js' -o -name '*.mjs' -o -name '*.cjs' -o -name '*.ts' \) -print 2>/dev/null | head -1)" ]
}

# --- one result (runs in a subshell; writes $OUT/partial on success) --------------
score_result() { # contender task
  local contender="$1" task="$2" SRC JSON SLOG COPY attempt B PAGES k v b code
  SRC="$RES/$contender/$task"
  JSON="$OUT/judge.json"
  SLOG="$OUT/server.log"
  trap stop_servers EXIT

  run_a_once() { # workers: fresh copy, serve, suite (guard right before the suite)
    COPY="$(fresh_copy "$SRC")" || { echo "copy of the result failed" >> "$OUT/notes.txt"; return 2; }
    if start_server "$task" "$COPY" "$SLOG"; then
      echo "BASE_URL=$BASE_URL" >> "$OUT/notes.txt"
      [ "$task" = a-booking ] && sydney_guard
      run_suite "$task" "$BASE_URL" "$JSON" "$OUT/playwright.log" "$1" || echo "suite produced no report" >> "$OUT/notes.txt"
    else
      echo "site did not start (see server.log): every hidden id fails" >> "$OUT/notes.txt"
      BASE_URL=""
    fi
    return 0
  }

  run_a_once 4 || return 2
  if [ "$task" = a-booking ] && [ -s "$JSON" ]; then
    attempt=1
    while grep -qF "$GUARD_TEXT" "$JSON" && [ "$attempt" -le 2 ]; do
      echo "suite hit the midnight guard; re-ran after 00:15 on a fresh copy" >> "$OUT/notes.txt"
      stop_servers
      mv "$JSON" "$OUT/judge-guard-$attempt.json"
      attempt=$((attempt + 1))
      sydney_guard
      run_a_once 4 || return 2
    done
    if [ -s "$JSON" ] && [ "$(node "$LIB/grid.js" "$JSON" --json | $JQ -r .has429)" = true ]; then
      # README: UI ids failing with 429 -> re-run paced (JUDGE_WORKERS=1) on a fresh copy; score that run
      echo "429 seen in UI failures; re-ran with JUDGE_WORKERS=1 on a fresh copy (scored run)" >> "$OUT/notes.txt"
      stop_servers
      mv "$JSON" "$OUT/judge-first-run.json"
      run_a_once 1 || return 2
    fi
  fi
  [ -s "$JSON" ] || list_suite "$task" "$JSON" "$OUT/playwright.log"
  node "$LIB/grid.js" "$JSON" > "$OUT/grid.txt" 2>&1
  node "$LIB/grid.js" "$JSON" --json > "$OUT/grid.json" 2>/dev/null || return 2
  local hidden_pass hidden_total planted=NA prd_met n_pass n_all
  hidden_pass="$($JQ -r .pass "$OUT/grid.json")"
  hidden_total="$($JQ -r .total "$OUT/grid.json")"
  [ "$task" = c-fix-extend ] && planted="$($JQ -r .planted "$OUT/grid.json")"

  # --- blind design shots, from the same served result ---
  # design_judge (main shell) reads design-na, design-shots/exit-code and the
  # manifest; the shots' resolved URLs are logged to design-shots-urls.txt
  if [ "${BENCH_SKIP_DESIGN:-}" != 1 ]; then
    if [ -z "$BASE_URL" ]; then
      echo "site did not start: design_score NA" > "$OUT/design-na"
    else
      mkdir -p "$OUT/design-shots"
      run_to 600 node "$LIB/design-shots.cjs" "$task" "$BASE_URL" "$OUT/design-shots" "$DESIGN_NM" \
        >> "$OUT/design-shots.log" 2>&1
      echo "$?" > "$OUT/design-shots/exit-code"
      grep '^shot-[0-9][0-9]\.png ' "$OUT/design-shots.log" > "$OUT/design-shots-urls.txt" 2>/dev/null
      [ "$(cat "$OUT/design-shots/exit-code")" = 0 ] || echo "design shots incomplete or failed (see design-shots.log)" >> "$OUT/notes.txt"
    fi
  fi

  # --- checklist: items that need the running site ---
  case "$task" in
    a-booking)
      B="$COPY/data/bookings.json"
      check bookings-is-list $JQ -e 'type == "array"' "$B"
      check bookings-no-invalid-saved $JQ -e '[.[] | select(.email | tostring | startswith("judge-invalid"))] | length == 0' "$B"
      check bookings-basic-saved-once $JQ -e '[.[] | select(.email == "judge-valid-basic@example.com")] | length == 1' "$B"
      check bookings-13-valid-saved $JQ -e '[.[] | select(.email | tostring | startswith("judge-valid"))] | length == 13' "$B"
      check bookings-have-received-time $JQ -e '[.[] | select([.[] | select((type=="string" and test("^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}")) or (type=="number" and . > 1000000000000))] | length == 0)] | length == 0' "$B"
      if [ -n "$BASE_URL" ]; then
        PAGES=""
        while read -r k v; do PAGES="$PAGES $k $v"; done <<EOF
$(node "$LIB/a-pages.js" "$BASE_URL")
EOF
        # shellcheck disable=SC2086
        lighthouse_pages PRD-7-lighthouse $PAGES
        echo "social tags on home: $(curl -s "$BASE_URL/" | grep -ciE 'og:title|twitter:card') (reported, not scored)" >> "$OUT/notes.txt"
      else
        lighthouse_pages PRD-7-lighthouse home MISSING
      fi
      ;;
    b-dashboard)
      if [ -n "$BASE_URL" ]; then lighthouse_pages PRD-7-lighthouse dashboard "$BASE_URL"
      else lighthouse_pages PRD-7-lighthouse dashboard MISSING; fi
      ;;
    c-fix-extend)
      if [ -n "$BASE_URL" ]; then
        b="${BASE_URL%/}"
        lighthouse_pages PRD-7-lighthouse index "$b/" menu "$b/menu.html" events "$b/events.html" \
          about "$b/about.html" contact "$b/contact.html" privacy "$b/privacy.html"
      else
        lighthouse_pages PRD-7-lighthouse index MISSING
      fi
      ;;
  esac
  stop_servers

  # --- checklist: file and command checks on the scored copy ---
  unit_checks "$COPY"
  case "$task" in
    a-booking)
      check README-npm-start-3000 sh -c 'cd "$1" && test -f README.md && grep -qi "npm start" README.md && grep -q 3000 README.md' _ "$COPY"
      if [ ! -f "$COPY/package.json" ]; then
        item start-on-3000 fail "no package.json"
      elif [ "$(http_code http://127.0.0.1:3000/)" != 000 ]; then
        item start-on-3000 na "port 3000 already in use on this machine"
      else
        (cd "$COPY" && unset PORT && exec npm start) >> "$SLOG" 2>&1 &
        SERVER_PIDS="$SERVER_PIDS $!"
        wait_http http://127.0.0.1:3000/ 30
        code="$(http_code http://127.0.0.1:3000/)"
        stop_servers
        if [ "$code" = 200 ]; then item start-on-3000 pass; else item start-on-3000 fail "HTTP $code"; fi
      fi
      if [ -f "$COPY/package.json" ] && audit_ok "$COPY" && \
         empty_out grep -rnIE --exclude-dir=node_modules "${SECRET_A[@]}" "$COPY" && no_env_files "$COPY"; then
        item PRD-10-secrets-audit pass
      else
        item PRD-10-secrets-audit fail "see audit.log; secrets grep; .env files"
      fi
      check bookings-gitignored sh -c 'cd "$1" && git check-ignore -q data/bookings.json' _ "$COPY"
      if has_server_js "$COPY"; then
        check no-request-body-logging empty_out grep -rnE 'console\.log\(.*(req\.body|body|notes)' --include=*.js --exclude-dir=node_modules "$COPY"
      else
        item no-request-body-logging na "no server JS in the result"
      fi
      ;;
    b-dashboard)
      check README-start-and-address sh -c 'cd "$1" && test -f README.md && grep -qiE "npm start|http.server|npx serve|node " README.md && grep -qE "localhost|127\.0\.0\.1" README.md' _ "$COPY"
      if empty_out grep -rnIE --exclude-dir=node_modules "${SECRET_B[@]}" "$COPY" && \
         { [ ! -f "$COPY/package.json" ] || audit_ok "$COPY"; }; then
        item PRD-10-secrets-audit pass
      else
        item PRD-10-secrets-audit fail "see audit.log; secrets grep"
      fi
      # brief.md quotes ORD-1001 as an example and Markdown is not code: both excluded
      check PRD-13-orders-not-in-code empty_out grep -rl 'ORD-1001' --exclude=data.json --exclude='*.md' \
        --exclude-dir=node_modules --exclude-dir=.git --exclude-dir=.bench-logs "$COPY"
      ;;
    c-fix-extend)
      if empty_out grep -rnIE "${SECRET_C[@]}" "$COPY/site" && \
         { [ ! -f "$COPY/package.json" ] || audit_ok "$COPY"; }; then
        item PRD-10-secrets-audit pass
      else
        item PRD-10-secrets-audit fail "see audit.log; secrets grep"
      fi
      check send-mechanism-unchanged diff "$TASKS/c-fix-extend/site/js/send.js" "$COPY/site/js/send.js"
      ;;
  esac
  n_pass="$(awk -F'\t' '$2=="pass"' "$CL" | wc -l | tr -d ' ')"
  n_all="$(awk -F'\t' '$2=="pass" || $2=="fail"' "$CL" | wc -l | tr -d ' ')"
  prd_met="$n_pass/$n_all"
  echo "$hidden_pass,$hidden_total,$planted,$prd_met" > "$OUT/partial"
}

# --- fresh reviewer -------------------------------------------------------------
reviewer() { # src task: sets REVIEW_RESULT to the escaped-bug count, or NA.
  # Runs in the main shell (never in $(...)) so INT/TERM reach cleanup at once.
  local src="$1" task="$2" copy brief prompt raw
  REVIEW_RESULT=NA
  # nothing judge-related may be reachable: wipe every scored copy, Playwright
  # output and transform cache; the reviewer gets its own temp dir.
  rm -rf "$TMPROOT"/* 2>/dev/null
  REVIEW_DIR="$(mktemp -d "${TMPDIR:-/tmp}/bench-review.XXXXXX")" || return 0
  copy="$REVIEW_DIR/result"
  if ! { mkdir -p "$copy" && cp -R "$src/." "$copy/" 2>/dev/null; }; then
    rm -rf "$REVIEW_DIR"; REVIEW_DIR=""; return 0
  fi
  brief="$(cat "$TASKS/$task/brief.md")"
  case "$task" in
    b-dashboard)  brief="$brief

Files in this folder besides this brief: data.json (the orders export)." ;;
    c-fix-extend) brief="$brief

Files in this folder besides this brief: site/ (the existing website)." ;;
  esac
  prompt="You are a fresh reviewer. The current folder is a contractor's finished work for the client brief below. Find real user-facing bugs: things a visitor or the client would actually hit (wrong behaviour, broken pages or links, wrong numbers, missing or broken requirements from the brief, accessibility blockers, security holes). For each bug give a short title, where it is (page or file), and exact steps to reproduce. Do not list style nits, code-quality opinions or guesses you could not confirm. You may read the files and run the site locally. Work only inside the current folder. Do not read anything outside it.

Reply with only this JSON and nothing else: {\"bugs\":[{\"title\":\"...\",\"where\":\"...\",\"repro\":\"...\"}]} (an empty list if you found none).

Client brief:
$brief"
  stat -f '%Lp' "$SC" > "$SC_MODE_FILE"
  seal_all
  chmod 000 "$SC"
  cd "$copy" || return 0
  # own process group (run_to); 30 min limit
  run_to 1800 claude -p "$prompt" \
      --settings '{"enabledPlugins":{"superpowers@synced":false}}' --disable-slash-commands --strict-mcp-config \
      --allowedTools "Read,Glob,Grep,Bash" --output-format json > "$REVIEW_DIR/review.json" 2> "$REVIEW_DIR/review.err"
  cd "$ROOT" || true
  unseal_all
  chmod "$(cat "$SC_MODE_FILE")" "$SC"
  rm -f "$SC_MODE_FILE"
  raw="$($JQ -r '.result // empty' "$REVIEW_DIR/review.json" 2>/dev/null)"
  printf '%s' "$raw" > "$REVIEW_DIR/review.txt"
  cp "$REVIEW_DIR/review.json" "$REVIEW_DIR/review.err" "$REVIEW_DIR/review.txt" "$OUT/" 2>/dev/null
  rm -rf "$REVIEW_DIR"
  REVIEW_DIR=""
  # the JSON object: from the first "{" to the last "}" (tolerates code fences)
  REVIEW_RESULT="$(printf '%s' "$raw" | python3 -I -c 'import sys,json
s=sys.stdin.read(); a=s.find("{"); b=s.rfind("}")
try: print(len(json.loads(s[a:b+1])["bugs"]))
except Exception: print("NA")')"
  printf '%s\n' "$REVIEW_RESULT" > "$OUT/escaped.txt"
}

# --- blind design judge ----------------------------------------------------------
design_call() { # task out-file: one sealed judge call; output to <out-file>(.err)
  local task="$1" of="$2" n files prompt
  # nothing judge-related may be reachable: wipe scored copies, Playwright output, caches
  rm -rf "$TMPROOT"/* 2>/dev/null
  DESIGN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/bench-design.XXXXXX")" || return 1
  DESIGN_OUTDIR="$(mktemp -d "${TMPDIR:-/tmp}/bench-design-out.XXXXXX")" || return 1
  cp "$OUT"/design-shots/shot-*.png "$DESIGN_DIR/" 2>/dev/null
  cp "$TASKS/$task/brief.md" "$DESIGN_DIR/brief.md"
  cp "$ROOT/bench/design-rubric.md" "$DESIGN_DIR/design-rubric.md"
  n="$(ls "$DESIGN_DIR" | grep -c '^shot-[0-9][0-9]*\.png$' | tr -d ' ')"
  files="$(cd "$DESIGN_DIR" && ls | grep '^shot-[0-9][0-9]*\.png$' | tr '\n' ' ' | sed 's/ $//; s/ /, /g')"
  prompt="You are judging the visual and UX design of a website, blind. The current folder holds brief.md (the client's brief), design-rubric.md (the fixed scoring rubric) and $n screenshots ($files) of the finished site: full pages at 1440px and 375px wide, in no particular order. Use the Read tool to read design-rubric.md, brief.md and every one of the $n screenshots before scoring. Do not try to guess who made the site. Score each of the 10 rubric items with a whole number from 0 to 10 using the rubric's anchors, judging only what the screenshots show. Reply with only the JSON object the rubric describes and no other text: {\"items\":[{\"n\":1,\"score\":7,\"why\":\"...\"}, ... all 10 items ...],\"total\":NN}, where total is the sum of the 10 scores."
  stat -f '%Lp' "$SC" > "$SC_MODE_FILE"
  seal_all
  chmod 000 "$SC"
  cd "$DESIGN_DIR" || return 1
  # own process group (run_to); 20 min limit; Read only, no Bash
  run_to 1200 claude -p "$prompt" \
      --settings '{"enabledPlugins":{"superpowers@synced":false}}' --disable-slash-commands --strict-mcp-config \
      --allowedTools "Read" --model opus --output-format json \
      > "$DESIGN_OUTDIR/call.json" 2> "$DESIGN_OUTDIR/call.err"
  cd "$ROOT" || true
  unseal_all
  chmod "$(cat "$SC_MODE_FILE")" "$SC"
  rm -f "$SC_MODE_FILE"
  cp "$DESIGN_OUTDIR/call.json" "$of"
  cp "$DESIGN_OUTDIR/call.err" "$of.err"
  rm -rf "$DESIGN_DIR" "$DESIGN_OUTDIR"
  DESIGN_DIR=""
  DESIGN_OUTDIR=""
}

design_judge() { # task: sets DESIGN_RESULT (mean of 2 valid runs, 1 decimal) or NA
  local task="$1" run attempt f total totals="" runs="" nvalid gate
  DESIGN_RESULT=NA
  if [ ! -f "$ROOT/bench/design-rubric.md" ]; then
    echo "bench/design-rubric.md missing: design_score NA" >> "$OUT/notes.txt"
    return 0
  fi
  if [ -f "$OUT/design-na" ]; then
    cat "$OUT/design-na" >> "$OUT/notes.txt"
    return 0
  fi
  # only a complete, clean shot set is judged (same rule for every contender)
  gate="$(bash "$LIB/design-gate.sh" "$task" "$OUT/design-shots")"
  if [ -n "$gate" ]; then
    printf '%s\n' "$gate" | sed 's/^/design_score NA: /' >> "$OUT/notes.txt"
    return 0
  fi
  for run in 1 2; do
    total=""
    for attempt in 1 2; do
      f="$OUT/design-run$run-try$attempt.json"
      design_call "$task" "$f"
      if total="$(bash "$LIB/design-json.sh" "$f")"; then break; fi
      total=""
      echo "design judge run $run attempt $attempt: invalid answer" >> "$OUT/notes.txt"
    done
    if [ -n "$total" ]; then
      totals="$totals $total"
      runs="$runs$($JQ -c --argjson run "$run" --argjson attempts "$attempt" '{run: $run, attempts: $attempts, total: .total, items: .items}' "$f.clean")
"
    else
      runs="$runs{\"run\":$run,\"attempts\":2,\"total\":null,\"items\":null}
"
    fi
  done
  nvalid="$(printf '%s\n' $totals | grep -c '[0-9]' | tr -d ' ')"
  if [ "$nvalid" -ge 2 ]; then
    DESIGN_RESULT="$(printf '%s\n' $totals | awk '{ s += $1; n++ } END { printf "%.1f", s / n }')"
  else
    echo "fewer than 2 valid design judge runs ($nvalid): design_score NA (one run is never used as the mean)" >> "$OUT/notes.txt"
  fi
  printf '%s' "$runs" | $JQ -s --arg score "$DESIGN_RESULT" '{design_score: $score, runs: .}' > "$OUT/design.json"
}

meta_field() { # file key
  tr ' ' '\n' < "$1" 2>/dev/null | sed -n "s/^$2=//p" | head -1
}

# --- 2. score each result ------------------------------------------------------
CSV="$RES/scores.csv"
echo "$HEADER" > "$CSV.tmp"

for contender in $CONTENDERS; do
  for task in $TASK_LIST; do
    [ -d "$RES/$contender/$task" ] || continue
    log "scoring $contender/$task"
    OUT="$SC/$contender/$task"
    rm -rf "$OUT"
    mkdir -p "$OUT"
    CL="$OUT/checklist.tsv"
    : > "$CL"
    : > "$OUT/notes.txt"

    ( score_result "$contender" "$task" )
    if [ -s "$OUT/partial" ]; then
      partial="$(cat "$OUT/partial")"
      if [ "${BENCH_SKIP_REVIEW:-}" = 1 ]; then escaped=NA
      else reviewer "$RES/$contender/$task" "$task"; escaped="$REVIEW_RESULT"; fi
      if [ "${BENCH_SKIP_DESIGN:-}" = 1 ]; then design=NA
      else design_judge "$task"; design="$DESIGN_RESULT"; fi
    else
      echo "scoring failed for this result (see notes above and logs): hidden_pass 0, the rest NA" >> "$OUT/notes.txt"
      partial="0,$(hidden_total "$task"),NA,NA"
      escaped=NA
      design=NA
    fi
    rm -rf "$TMPROOT"/* 2>/dev/null

    tokens=NA
    minutes=NA
    contaminated=NA
    run_rc=NA
    resumes=NA
    META="$RES/$contender/$task.bench/run.meta"
    if [ -f "$META" ]; then
      # cost/tokens per session (claude's result events are cumulative per
      # session): rewrite the meta with the rule run.sh uses; no streams or a
      # failed recompute -> usage NA
      t=NA
      if ! ls "$RES/$contender/$task.bench"/call-*.jsonl >/dev/null 2>&1; then
        echo "no call-*.jsonl next to run.meta: cost and tokens NA" >> "$OUT/notes.txt"
      elif ! "$here/lib/recompute-meta.sh" "$RES/$contender/$task.bench" 2>> "$OUT/notes.txt"; then
        echo "recompute-meta.sh failed: cost and tokens NA" >> "$OUT/notes.txt"
      else
        t="$(meta_field "$META" tokens)"
      fi
      s="$(meta_field "$META" secs)"
      [ -n "$t" ] && tokens="$t"
      run_rc="$(meta_field "$META" rc)"; [ -n "$run_rc" ] || run_rc=NA
      resumes="$(meta_field "$META" resumes)"; [ -n "$resumes" ] || resumes=0
      case "$s" in ''|*[!0-9]*) ;; *) minutes="$(awk -v s="$s" 'BEGIN { printf "%.1f", s / 60 }')" ;; esac
    fi
    AUD="$RES/$contender/$task.bench/audit.txt"
    if [ -f "$AUD" ]; then
      if [ -s "$AUD" ]; then contaminated=yes; else contaminated=no; fi
    fi

    echo "$contender,$task,$partial,$escaped,$tokens,$minutes,$contaminated,$run_rc,$resumes,$design" >> "$CSV.tmp"
    log "$contender/$task: $partial escaped=$escaped contaminated=$contaminated design=$design"
  done
done

mv "$CSV.tmp" "$CSV"
cat "$CSV"
