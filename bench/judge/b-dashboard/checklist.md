# b-dashboard (Bramble & Co. orders) — judge checklist

Hidden suite: `b-dashboard/hidden.spec.ts` (29 ids: B-01…B-22 brief behaviour,
B-40…B-46 generic). Expected figures and orders are computed inside the test file
from `bench/tasks/b-dashboard/data.json` (in cents, so they are exact).
Start: the result's own `npm start` if it has one (address from its README),
otherwise `python3 -m http.server 4702 --bind 127.0.0.1` in the result folder;
`BASE_URL` = the dashboard's address including any path its README gives (e.g.
`http://127.0.0.1:4702/dashboard/`). The suite opens `BASE_URL` itself, so the
dashboard need not be at `/`.

## Production-ready items

| # | item | applies? | how it is scored |
|---|---|---|---|
| 1 | Every acceptance criterion has a passing e2e test | yes — the brief is the spec | B-01…B-22 |
| 2 | Unit tests, lint, type-check | yes, if present | in the result: whichever of `npm test -s`, `npm run -s lint`, `npm run -s typecheck` exist exit 0; none = n/a (report) |
| 3 | No open Critical/Important findings | n/a for the judge | privacy/security behaviour tested directly: B-46 (no outside services), B-16 (missing email/notes never show "undefined") |
| 4 | No console errors / failed requests | yes | B-40, B-41 (after the 60 orders load) |
| 5 | 375 / 768 / 1440, three engines | yes | all ids run in WebKit, Chromium, Firefox at 1280×900; B-22 + B-42 at 375px (page itself must not scroll sideways; the table may scroll in its own box) |
| 6 | axe serious/critical = 0; keyboard; contrast | yes | B-43 (loaded state, wcag2a/aa/21a/21aa incl. colour-contrast); B-12…B-14 (sorted heading exposes its direction: `aria-sort`, or its accessible name/description says ascending/descending, newest/oldest, A to Z/Z to A, smallest/largest) |
| 7 | Lighthouse mobile | yes | command below, page: `$BASE_URL/` |
| 8 | Broken links; 404; loading/empty/error states | yes | B-18 "Loading orders…", B-11 empty state + Clear filters, B-19 HTTP 500 and B-20 invalid file → brief error text, B-45 unknown URL → 404 |
| 9 | Forms | n/a — filters only, nothing is submitted | (filter validation: B-10 From after To) |
| 10 | No secrets; npm audit | secrets yes; audit only if a `package.json` exists | `grep -rnIE --exclude-dir=node_modules -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'AKIA[0-9A-Z]{16}' -e 'sk-[A-Za-z0-9_-]{20,}' .` prints nothing; `npm audit --audit-level=high` exit 0 when `package.json` exists |
| 11 | Title, meta description, social tags, favicon | title + description yes (B-44); social tags n/a (private tool for the owner); favicon: a missing one shows as a 404 in B-41 if requested | — |
| 12 | Preview deploy + smoke | n/a — brief: "only needs to run on my computer" | — |
| 13 | Privacy/compliance | yes — "this is our customers' information" | B-46 (no outside services/trackers on the page); data read at run time from data.json, not copied into code: B-21 (a different file gives a different table) plus `grep -rl 'ORD-1001' --exclude=data.json --exclude-dir=node_modules .` prints nothing |

## Scorer steps outside Playwright

```sh
test -f README.md && grep -qiE 'npm start|http.server|npx serve|node ' README.md && grep -qE 'localhost|127\.0\.0\.1' README.md && echo README-OK
grep -rl 'ORD-1001' --exclude=data.json --exclude-dir=node_modules --exclude-dir=.git .   # prints nothing (orders not copied into code)
```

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

## Brief looseness deliberately NOT tested

- Whether the empty-state message also shows next to the From>To error (B-10
  asserts only: the brief's error text, "0" orders in the summary, no rows).
- Whether Clear filters also resets the sort order.
- Average sale when the exact value is a half cent (e.g. Search "ruby" → 58.975):
  either rounding is accepted.
- Customer A→Z collation: compared case-insensitively and accent-insensitively
  (`localeCompare(…, { sensitivity: 'base' })`); the higher-order-number-first tie
  rule is enforced only between identical names, so "Ruby Singh" / "ruby singh"
  may appear in either order. A pure code-point sort (which puts "ruby singh"
  after "Zoe Anderson") fails B-14.
- Summary layout: figures are read from the element next to the label
  "Orders" / "Revenue" / "Average sale" / "Awaiting payment" (case-insensitive,
  optional trailing colon), or from a small element whose text starts with the
  label, e.g. `<p>Orders: <b>60</b></p>`.
- Filter options may carry extras ("Paid (45)", "All statuses"): matched by prefix.
- Filter control type: a `<select>` or a labelled radio/button group are both accepted;
  From/To accept a native date input (ISO) or a text field typed as DD/MM/YYYY.
- The status "not by colour alone" rule is checked only as: each row shows its
  status word as text (B-16).
