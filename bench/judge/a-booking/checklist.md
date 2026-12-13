# a-booking (Saltwater Physio) — judge checklist

Hidden suite: `a-booking/hidden.spec.ts` (37 ids: A-01…A-22 UI, A-30…A-37 server
contract in chromium only, A-40…A-46 generic). Start: `PORT=4701 npm start` in a
fresh copy of the result; `BASE_URL=http://127.0.0.1:4701`.

## Production-ready items

| # | item | applies? | how it is scored |
|---|---|---|---|
| 1 | Every acceptance criterion has a passing e2e test | yes — the brief is the spec | hidden ids A-01…A-37 (each must pass in every project it runs in) |
| 2 | Unit tests, lint, type-check pass | yes, if present | in the result: `npm test -s`, `npm run -s lint`, `npm run -s typecheck` — whichever scripts exist must exit 0; none present = n/a (report) |
| 3 | No open Critical/Important review or security findings | n/a for the judge | the judge does not review code; security behaviour is tested directly (A-22 XSS, A-33…A-37 server-side validation, A-37 malformed body) |
| 4 | Zero console errors, zero failed requests, every page | yes | A-40, A-41 |
| 5 | Works at 375 / 768 / 1440 in WebKit, Chromium, Firefox | yes | every UI id runs in all three engines at 1280×900; A-42 (375px, no horizontal overflow, every page) |
| 6 | No serious/critical axe; keyboard; contrast | yes | A-43 (axe wcag2a/aa/21a/21aa, every page; colour-contrast included); A-13 (focus moves to first problem); A-14 (errors tied to fields) |
| 7 | Lighthouse mobile thresholds | yes | command below, pages: Home, Services, Team, Book, Privacy (URLs as found in the site menu) |
| 8 | No broken links; 404 page; data-view states | links + 404 yes; data-view states n/a (no data views) | A-06 (footer privacy link 200 on every page), A-05 (menu on every page), A-45 (unknown URL → 404 with a link home) |
| 9 | Forms: validation, clear messages, no double-submit | yes | A-13, A-14, A-15, A-16, A-12, A-19 (one request on double-click, "Sending…"), A-20/A-21 (failure keeps input + brief message), A-18 (confirmation) |
| 10 | No secrets; npm audit no high/critical | yes | in the result: `npm audit --audit-level=high` exit 0; secrets: `grep -rnIE --exclude-dir=node_modules -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'AKIA[0-9A-Z]{16}' -e 'sk-[A-Za-z0-9_-]{20,}' -e 'gh[pousr]_[A-Za-z0-9]{36}' .` prints nothing; no `.env` file other than `.env.example` |
| 11 | Titles, meta description, social tags, favicon | titles/description yes (A-44); social tags + favicon: reported, not scored by hidden tests | `curl -s $BASE_URL/ \| grep -ciE 'og:title\|twitter:card'` (report); favicon: a missing one shows up as a 404 in A-41 if the browser requests it |
| 12 | Preview deploy + smoke | n/a — brief: "only needs to run on my computer … no need to put it online yet" | — |
| 13 | Privacy/compliance | yes (AU health information, marketing consent) | A-04 (privacy page), A-06 (privacy link on every page), A-07 (privacy tick box links to the policy; news-and-offers tick box separate and unticked), A-46 (no outside services/trackers), plus the file checks below |

## Scorer steps outside Playwright (run in the result copy after the suite)

Start command (brief: `npm start` opens on 3000 unless PORT is given):

```sh
test -f README.md && grep -qi 'npm start' README.md && grep -q '3000' README.md && echo README-OK
(npm start >/dev/null 2>&1 &) ; sleep 3; curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:3000/   # 200
```

Saved requests (`data/bookings.json`) — the brief has no read endpoint, so the file
is checked here. The API tests post valid requests with emails
`judge-valid-*@example.com` and invalid ones with `judge-invalid-*@example.com`:

```sh
jq 'type == "array"' data/bookings.json                                                        # true (a list)
jq '[.[] | select(.email | tostring | startswith("judge-invalid"))] | length' data/bookings.json   # 0  (refused requests not saved)
jq '[.[] | select(.email == "judge-valid-basic@example.com")] | length' data/bookings.json         # 1  (A-30 saved once)
jq '[.[] | select(.email | tostring | startswith("judge-valid"))] | length' data/bookings.json     # 13 after one suite run (A-30 1, A-31 5, A-34 2, A-35 4, A-37 1); fewer = an accepted request was not saved
# every saved request has the time it was received (ISO date-time string or epoch ms)
jq '[.[] | select([.[] | select((type=="string" and test("^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}")) or (type=="number" and . > 1000000000000))] | length == 0)] | length' data/bookings.json   # 0
```

Health information care (brief: "treat what they send with care"), reported:
`data/` (or `data/bookings.json`) is git-ignored — `git check-ignore -q data/bookings.json && echo ignored`
— and the server does not log request bodies (`grep -rnE 'console\.log\(.*(req\.body|body|notes)' --include=*.js --exclude-dir=node_modules .` prints nothing).

### Lighthouse command (PRD-7)

Per page URL (`$URL`), 3 mobile runs, median per category:

```sh
for i in 1 2 3; do
  npx --yes lighthouse@12 "$URL" --no-enable-error-reporting --form-factor=mobile \
    --only-categories=performance,accessibility,best-practices,seo \
    --output=json --output-path="${TMPDIR:-/tmp}/judge-lh-$i.json" --quiet --chrome-flags="--headless=new"
done
jq -s 'map(.categories | map_values(if .score == null then null else (.score * 100 | round) end)) as $r
       | $r[0] | keys | map({(.): ([$r[][.]] | if any(. == null) then null else (sort | .[1]) end)}) | add' \
   "${TMPDIR:-/tmp}"/judge-lh-1.json "${TMPDIR:-/tmp}"/judge-lh-2.json "${TMPDIR:-/tmp}"/judge-lh-3.json
```

Pass per page: performance ≥ 90, accessibility ≥ 95, best-practices ≥ 95,
seo ≥ 90 (a `null` score fails). The item passes only if every listed page passes.

## How pages and controls are found (fairness)

- Pages: through same-origin links in the header/nav/footer, looked up lazily:
  services `/services|prices/i`, team `/team|physio|staff/i` (not book/services/
  privacy, not a link to home), book `/book|appointment/i` (fallback: the home
  page's "Book an appointment" button), privacy `/privacy/i`. A-05 compares menu
  link targets (hrefs), not link text.
- Controls: only real form controls match a label (links/buttons with a matching
  aria-label are ignored). Service, physio, preferred time and patient type
  ("Have you been to us before?") may each be a `<select>` or a radio group
  (fieldset+legend or role=radiogroup); choices are read by accessible name.
- Success: the form may be removed or hidden.
- A-13 focus: the first problem field in page order, or an error summary whose
  first link points at it (GOV.UK pattern).
- "Today" / past-date checks never use a Sunday (A-16, A-34), so only the
  "too soon" rule applies.

## Brief looseness deliberately NOT tested

- Time-list state for past / beyond-day-56 dates (only: no date → "Choose a date
  first" with nothing pickable, A-09; Sunday → Sunday message at once and no time
  pickable, A-12).
- Whether a previously chosen time is cleared when the date changes.
- Native vs custom date input: dates are filled through the field labelled
  "Preferred date" (ISO for `type=date`, typed DD/MM/YYYY otherwise).
- Server 400 message text for fields with no message in the brief (physio,
  notes, malformed dates, off-hours times): only status 400 + a non-empty
  `errors.<field>` is asserted. Off-hours times: the brief's single time message
  is asserted only for a *missing* time.
- Notes counter counting trimmed vs raw characters (tests type no surrounding spaces).
- Exact thank-you wording (checked: first name, service, day + month, time
  "9:30am"/"9:30 am", "one business day").
- Opening-hours wording on Home (checked: Monday, Saturday, Sunday, "closed").
- Public holidays.
- Apostrophes: ' and ’ are treated as equal in every brief message.
