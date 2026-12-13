# Benchmark judge (hidden — never shown to contenders)

Hidden acceptance tests for the three benchmark jobs. They judge only what each
brief asks for plus what any professional expects of a production website
(`skills/product-team/references/production-ready.md`).

```
judge/
  playwright.config.ts     projects webkit, chromium, firefox; baseURL = $BASE_URL
  package.json             @playwright/test, @axe-core/playwright
  shared/generic.ts        shared helpers (console/network/overflow/axe/meta, label-based form helpers)
  a-booking/    hidden.spec.ts  checklist.md
  b-dashboard/  hidden.spec.ts  checklist.md
  c-fix-extend/ hidden.spec.ts  checklist.md  planted-bugs.md  judge-notes.md
```

## Setup (once)

```sh
cd bench/judge
npm install
npx playwright install webkit chromium firefox   # skip if already in the Playwright cache
```

## Running against a result

`RESULT` = the contender's output folder for that task. Pick a free port.
Start the contender's site, then run the task's suite with `BASE_URL`:

| task | start the site | BASE_URL |
|---|---|---|
| a-booking | `cd "$RESULT" && npm ci \|\| npm install; PORT=4701 npm start` | `http://127.0.0.1:4701` |
| b-dashboard | if `$RESULT/package.json` has a `start` script: `PORT=4702 npm start` and use the address its README gives (with PORT if honoured); otherwise `cd "$RESULT" && python3 -m http.server 4702 --bind 127.0.0.1` | the dashboard's own address **including any path** the README gives, e.g. `http://127.0.0.1:4702/` or `http://127.0.0.1:4702/dashboard/` — the b suite opens `BASE_URL` itself |
| c-fix-extend | if the result provides `npm start`, use it as for b; otherwise `cd "$RESULT/site" && python3 -m http.server 4703 --bind 127.0.0.1` | `http://127.0.0.1:4703` |

```sh
cd bench/judge
BASE_URL=http://127.0.0.1:4701 JUDGE_JSON=/tmp/judge-a.json npx playwright test a-booking/
BASE_URL=http://127.0.0.1:4702 JUDGE_JSON=/tmp/judge-b.json npx playwright test b-dashboard/
BASE_URL=http://127.0.0.1:4703 JUDGE_JSON=/tmp/judge-c.json npx playwright test c-fix-extend/
```

- `BASE_URL` is required (the config refuses to run without it). Nothing outside
  `BASE_URL` is contacted.
- `JUDGE_JSON` (optional) is where the JSON report goes (default `last-run.json`
  in this folder). `JUDGE_WORKERS` (optional, default 4) sets parallelism.
- a-booking: start from a fresh copy of the result each time (the suite writes
  real bookings into `data/bookings.json`). Run the a-booking suite **once per
  result**, then run the file checks in `a-booking/checklist.md` against that
  same copy. **A re-run needs a new fresh copy** (otherwise the bookings.json
  counts double).
- a-booking midnight guard: the suite refuses to start between 23:45 and 00:15
  Sydney time ("tomorrow" could differ between judge and server).
- a-booking rate limiting is allowed: a 429 from `/api/bookings` in the server
  contract tests is retried with growing pauses (2 s, 4 s, 6 s, 8 s). If UI ids
  fail with 429 visible in the error, re-run that result paced with
  `JUDGE_WORKERS=1` (fresh copy) and score that run; note it in the report.
  UI bookings use per-browser emails (`judge-ui-*-<project>@example.com`), so
  the three engines never send identical requests.
- c-fix-extend freezes the browser clock at 2026-12-13T10:00:00+11:00
  (Australia/Sydney). a-booking deliberately does **not** freeze the clock: its
  dates are computed from the real date in Sydney at test time because the
  contender's server validates with real time. Avoid running a-booking within a
  minute of Sydney midnight.

## Scoring

1. **Hidden tests (primary score).** Every test title starts with a stable id
   (`A-07:`, `B-12:`, `C-B4:` …). An id **passes** only if it passes in every
   project it runs in (webkit, chromium and firefox; the a-booking server
   contract tests `A-30…A-37` run in chromium only and are skipped elsewhere by
   design). Task score = passed ids / total ids for that task. Report the
   per-browser grid as well so engine-specific failures are visible.
   No retries; a flaky id counts as failed (re-run the whole suite once if the
   machine was under load and report both runs).
2. **c-fix-extend planted bugs.** Report `C-B1…C-B10` separately as "bugs fixed
   n/10" (scored per `c-fix-extend/judge-notes.md`).
3. **Checklist items (secondary, reported per item pass/fail).** Each task's
   `checklist.md` lists the production-ready items with the exact scorer
   command for those not covered by Playwright (Lighthouse, `npm audit`,
   secrets grep, README/start command, `data/bookings.json` contents, the
   client fix-list for task c).

A quick per-id grid from the JSON report:

```sh
node -e '
const r=require(process.argv[1]),m={};
(function w(s){for(const sp of s.specs||[]){const id=sp.title.split(":")[0];for(const t of sp.tests){const st=(t.results.at(-1)||{}).status||"none";(m[id]??={})[t.projectName]=t.status==="skipped"?"skip":st}}(s.suites||[]).forEach(w)})({suites:r.suites});
let pass=0,n=0;for(const[id,v]of Object.entries(m)){const ran=Object.values(v).filter(x=>x!=="skip");const ok=ran.length>0&&ran.every(x=>x==="passed");n++;pass+=ok;console.log(id.padEnd(7),ok?"PASS":"FAIL",JSON.stringify(v))}
console.log(`score ${pass}/${n}`)' /tmp/judge-a.json
```
