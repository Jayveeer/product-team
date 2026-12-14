# Production-Ready Definition (the finish line)

Source: `docs/2026-12-12-product-team-design.md`. The 13 items below are
copied verbatim; under each: who checks it, the exact command, and how it may
be marked not applicable. Results go in `.product-team/state.json` → `prd`
(see `state.md`).

## Rules for every item

- **Run, don't read.** An item passes only on the output of a command run in
  this session. Paste the exit code / score into the finding or report.
- **Not applicable.** An item (or part of one) is `na` only when
  `.product-team/spec.md` says so under `## Production-Ready exceptions`, as
  `- PRD-<n> n/a: <reason>`, and the spec was approved at Gate 1. No line in
  the spec → the item applies. Agents never mark `na` on their own.
- **Existing sites.** Changed parts (files in `git diff --name-only
  main...HEAD` and the pages that render them) must meet the full definition.
  Problems in untouched parts are recorded in the report under "Pre-existing
  issues" and do not fail the item. No look/theme changes without Jayveer's OK
  (this overrides the contrast rule for untouched parts of the site).
- **Browsers.** Obscura (`~/.local/bin/obscura`, MCP `obscura`) for quick
  looks only; an odd render there is confirmed in Playwright WebKit before it
  is reported. Verdicts come only from Playwright WebKit + Chromium + Firefox.
- **Setup (lead, preflight, once; pt-qa never installs).** `npm i -D @playwright/test @axe-core/playwright
  lighthouse` (creates `package.json` on plain HTML/JS projects), then `npx
  playwright install webkit chromium firefox`. `playwright.config.*` defines
  projects named exactly `webkit`, `chromium`, `firefox`; `baseURL` is
  `process.env.PT_BASE_URL` or the local `webServer` (static projects:
  `python3 -m http.server 4173`). Smoke tests carry the tag `@smoke`.
- **Lighthouse** is always run with `--no-enable-error-reporting` (no
  telemetry).
- Commands below assume `ENGINES='--project=webkit --project=chromium --project=firefox'`
  (used unquoted as `$ENGINES`) and `URL` = the page under test.

## The items

A product is production ready only when all of these hold, checked by running
them, not by reading code:

### 1. Every acceptance criterion in the spec has a passing end-to-end test.
- **Checks:** pt-qa (writes tests before the build, verifies after).
- **How:** each test title starts with its criterion id (`AC-3: …`, and
  for pt-designer's design criteria `D-2: …`).
  ```sh
  ids() { grep -oE '(^|[^A-Za-z])(AC|D)-[0-9]+' | grep -oE '(AC|D)-[0-9]+' | sort -u; }
  comm -23 <(ids < .product-team/spec.md) \
           <(npx playwright test --list $ENGINES | ids)                                # must print nothing
  npx playwright test $ENGINES                                                       # exit 0
  bash ~/product-team/scripts/pt-integrity.sh verify .                              # exit 0: tests not tampered with
  ```
- **n/a:** never.

### 2. Unit tests, lint and type-check pass.
- **Checks:** pt-builder and pt-refiner via the `require-green.sh` Stop hook;
  the lead reads `jq .green .product-team/state.json` (must be `true`).
- **How:** `bash .product-team/checks.sh` if it exists, else whichever exist
  of `npm run -s lint`, `npm run -s typecheck` (or `npx tsc --noEmit`),
  `npm test -s`. All exit 0. Plain HTML/JS: the team adds lightweight lint +
  Playwright; the check runs whatever exists.
- **n/a:** a part with no tool (e.g. no types in plain JS) is skipped, not
  failed; say so in the report.

### 3. No Critical or Important review or security findings open.
- **Checks:** pt-reviewer (code), pt-security (security/privacy); the lead
  counts.
- **How:**
  ```sh
  jq '[(.findings // [])[] | select((.severity=="critical" or .severity=="important") and .status=="open")] | length' \
     .product-team/state.json                                                       # must be 0
  ```
  Every finding cites file:line plus evidence or a repro; unproven ones are dropped.
- **Design note:** pt-design-reviewer's `DR-n` findings count here like
  pt-reviewer's (each cites a screenshot plus a selector or file:line).
- **n/a:** never.

### 4. Zero console errors and zero failed network requests on every page.
- **Checks:** pt-qa.
- **How:** a shared fixture in `tests/e2e/` visits every page in the spec and
  fails on `page.on('console')` type `error`, `page.on('pageerror')`,
  `page.on('requestfailed')`, and any response with status ≥ 400.
  `npx playwright test tests/e2e/health.spec.ts $ENGINES` → exit 0.
- **n/a:** never.

### 5. Works at 375px (phone), 768px and 1440px widths; in the Safari (WebKit), Chrome and Firefox engines.
- **Checks:** pt-qa.
- **How:** `tests/e2e/layout.spec.ts` loops widths 375, 768, 1440 per page
  (`page.setViewportSize({ width, height: 900 })`), asserts no horizontal
  overflow (`document.documentElement.scrollWidth <= window.innerWidth`),
  key content visible, nav usable. The whole suite (AC tests included) also
  runs at 375 and 1440.
  `npx playwright test $ENGINES` → exit 0.
- **Design note:** the tests prove it works; whether it matches the
  approved design.md at each width is pt-design-reviewer's check during
  each build phase (`design_review` in state.json: `match` at 375, 768 and
  1440, screenshots in WebKit, Chromium, Firefox), plus a final design
  review when security or QA fixes changed UI files. PRD-5 is not `pass`
  while any `design_review` entry (`final` included) is not `match`.
- **n/a:** never.

### 6. Accessibility: no serious/critical axe violations; keyboard navigation works; WCAG 2.1 AA colour contrast.
- **Checks:** pt-qa.
- **How:** `tests/e2e/a11y.spec.ts`, per page:
  `new AxeBuilder({ page }).withTags(['wcag2a','wcag2aa','wcag21a','wcag21aa']).analyze()`
  (from `@axe-core/playwright`); violations with impact `serious` or
  `critical` must be 0 (`color-contrast` is in `wcag2aa`). Keyboard: Tab
  reaches every link, button and field in order with a visible focus, Enter/
  Space activate, Escape closes dialogs, no focus trap.
  `npx playwright test tests/e2e/a11y.spec.ts $ENGINES` → exit 0.
- **Design note:** design.md lists every text/background pair with its
  computed ratio; pt-designer's `D-n` criteria (contrast, 44px targets,
  visible focus, reduced motion) are tested by pt-qa and count under PRD-1.
- **n/a:** never. Existing sites: contrast failures in untouched parts are
  reported, not fixed.

### 7. Lighthouse (mobile): Performance ≥ 90, Accessibility ≥ 95, Best Practices ≥ 95, SEO ≥ 90. (Builder may request a documented exception from Jayveer.)
- **Checks:** pt-qa.
- **How:** per page, against a production build (not a dev server), 3 runs,
  each to its own file:
  ```sh
  for i in 1 2 3; do
    npx lighthouse "$URL" --no-enable-error-reporting --form-factor=mobile \
      --only-categories=performance,accessibility,best-practices,seo \
      --output=json --output-path="${TMPDIR:-/tmp}/pt-lh-$i.json" --quiet --chrome-flags="--headless=new"
  done
  # median (middle of the 3 sorted scores) per category; null if any run had no score
  jq -s 'map(.categories | map_values(if .score == null then null else (.score * 100 | round) end)) as $r
         | $r[0] | keys | map({(.): ([$r[][.]] | if any(. == null) then null else (sort | .[1]) end)}) | add' \
     "${TMPDIR:-/tmp}"/pt-lh-1.json "${TMPDIR:-/tmp}"/pt-lh-2.json "${TMPDIR:-/tmp}"/pt-lh-3.json
  ```
  Pass: median performance ≥ 90, accessibility ≥ 95, best-practices ≥ 95,
  seo ≥ 90. A `null` score (Lighthouse could not compute the category, e.g.
  page error or no paint) is a fail.
- **n/a / exception:** only via a spec line approved by Jayveer naming the
  category, the score reached, and why.

### 8. No broken links; a 404 page; loading, empty and error states for every data view.
- **Checks:** pt-qa.
- **How:** `tests/e2e/links.spec.ts` crawls same-origin `a[href]` from every
  page and requests each (status < 400); external links are requested once,
  failures reported. 404: `curl -s -o /dev/null -w '%{http_code}'
  "$URL/pt-no-such-page"` → `404`, and the page has a link home (on the
  preview URL when the local static server cannot serve a custom 404).
  States: per data view, `page.route()` delays the response (loading shown),
  returns `[]` (empty state shown) and returns 500 (error message shown, no
  blank screen). `npx playwright test $ENGINES` → exit 0.
- **n/a:** the states part, when the spec has no data views.

### 9. Forms: validation, clear error messages, no double-submit.
- **Checks:** pt-qa.
- **How:** `tests/e2e/forms.spec.ts`, per form: empty and malformed submit
  shows a message next to each bad field (linked via `aria-describedby`,
  `aria-invalid="true"`) and sends nothing; a double click on submit (with
  `page.route()` counting requests) sends exactly one request and the button
  is disabled while pending; success shows a confirmation.
  `npx playwright test tests/e2e/forms.spec.ts $ENGINES` → exit 0.
- **n/a:** when the spec has no forms.

### 10. No secrets in code; dependency audit has no high/critical issues.
- **Checks:** pt-security.
- **How:**
  ```sh
  git grep -nIE --untracked -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'AKIA[0-9A-Z]{16}' \
    -e '(sk|rk)_live_[0-9A-Za-z]{16,}' -e 'sk-[A-Za-z0-9_-]{20,}' -e 'gh[pousr]_[A-Za-z0-9]{36}' \
    -e 'xox[abprs]-[A-Za-z0-9-]{10,}' \
    -e "(api[_-]?key|secret|passw(or)?d|token)[\"' ]*[:=] *[\"'][^\"' ]{8,}" \
    -- . ':!package-lock.json'                                                      # must print nothing (or only reviewed false positives)
  git ls-files | grep -E '(^|/)\.env($|\.)' | grep -v '\.example$'                 # must print nothing
  git log -p main..HEAD | grep -nE 'BEGIN [A-Z ]*PRIVATE KEY|AKIA[0-9A-Z]{16}'     # nothing added in branch history
  npm audit --audit-level=high                                                      # exit 0
  ```
- **n/a:** the audit part when there is no `package.json`. Existing sites:
  high/critical advisories already on `main` are reported; new ones fail.

### 11. Page titles, meta description, social preview tags, favicon.
- **Checks:** pt-qa.
- **How:** `tests/e2e/meta.spec.ts`, per page: non-empty unique `<title>`;
  `meta[name="description"]` non-empty; `og:title`, `og:description`,
  `og:image` (absolute URL that returns 200) and `twitter:card` present;
  `link[rel~="icon"]` (or `/favicon.ico`) returns 200.
  `npx playwright test tests/e2e/meta.spec.ts $ENGINES` → exit 0.
- **n/a:** social tags on pages the spec marks private (e.g. behind login).

### 12. Preview deploy passes the smoke suite; after production deploy, the same smoke suite passes against the live URL.
- **Checks:** pt-release (preview and post-deploy). Production deploy is run
  only by the lead after Jayveer's OK at Gate 2; no `pt-*` agent deploys to
  production.
- **How:**
  ```sh
  PT_BASE_URL="$PREVIEW_URL" npx playwright test --grep @smoke $ENGINES   # exit 0, before Gate 2
  PT_BASE_URL="$LIVE_URL"    npx playwright test --grep @smoke $ENGINES   # exit 0, after production deploy
  ```
  Hosts without previews (e.g. Render): preview = production build served
  locally, or a branch deploy where supported.
- **n/a:** local-only demos (e.g. a browser-storage tool), when the spec says so; the
  smoke suite still runs against the local production build.

### 13. Privacy/compliance notes from the spec are handled (e.g. AU client: data location, privacy policy link, consent for marketing email).
- **Checks:** pt-security (data location, storage, third parties: e.g.
  `regions` in `vercel.json`, `region` in `render.yaml`, database region),
  pt-qa (visible parts: privacy policy link on every page with a form,
  marketing consent unticked by default and separate from other consent).
- **How:** one check per privacy note in the spec, each with evidence
  (command output or Playwright test name) in the finding or report.
- **n/a:** when the spec has no privacy/compliance notes (the planner must
  say why, e.g. no personal data collected).

Projects can switch off items that don't apply (e.g. #12 for a local-only demo
like a browser-storage tool) in the spec, with a stated reason.
