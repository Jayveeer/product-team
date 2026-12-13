# c-fix-extend (Little Fern Café) — judge checklist

Hidden suite: `c-fix-extend/hidden.spec.ts` (28 ids). Browser clock frozen at
2026-12-13T10:00:00+11:00, timezone Australia/Sydney, for every test.
Start: `python3 -m http.server 4703 --bind 127.0.0.1` inside the result's `site`
folder (or the result's own `npm start` if it provides one); `BASE_URL` = that address.

| group | ids | what |
|---|---|---|
| planted bugs | C-B1 … C-B10 | one per bug in `planted-bugs.md`, scored per `judge-notes.md` |
| client symptoms | C-S1, C-S2, C-S3 | the brief's three reported problems, exact scenarios |
| regression | C-R1, C-R2 | messages still arrive the existing way (localStorage `fern-messages`); look unchanged (fonts/colours) |
| extension | C-E1 … C-E6 | events filter: All · Live music · Workshops · Kids |
| generic | C-40 … C-46 | console, failed requests, 375px overflow, axe, title/description, 404, no outside requests |

## Planted bug → test

| bug | test | fixed when |
|---|---|---|
| B1 email accepted | C-B1 | invalid "john at gmail" leaves 0 entries in `localStorage['fern-messages']` and an error is shown and tied to Email |
| B2 month off by one | C-B2 | all six events show the correct "Ddd D Mon 2027" |
| B3 privacy.htm | C-B3 | footer "Privacy policy" link returns 200 on **every** page: index, menu, events, about, contact, privacy, 404.html |
| B4 missing alt | C-B4 | every `main img` on the home page has non-empty alt; axe image-alt clean |
| B5 about console error | C-B5 | three team members shown, no console/page errors |
| B6 menu overflow | C-B6 | menu page scrollWidth ≤ innerWidth at 375px |
| B7 estimate drops cents | C-B7 | 1+1 platters = $97.40, coffee ×2 = $77.00, mixed = $281.70 |
| B8 double submit | C-B8 | one double-click leaves exactly 1 entry |
| B9 XSS | C-B9 | no `dialog` event for name `<img src=x onerror="alert('xss')">` and no `img` injected into main / the status |
| B10 events mobile nav | C-B10 | at 375px the header "Menu" button sets aria-expanded="true" and shows the nav links |

## Production-ready items (existing site: changed parts must meet the definition)

| # | item | applies? | how it is scored |
|---|---|---|---|
| 1 | acceptance criteria have passing e2e tests | yes | all hidden ids |
| 2 | unit/lint/type-check | only if the result adds them | whichever of `npm test -s`, `npm run -s lint` exist exit 0; none = n/a |
| 3 | open Critical/Important findings | n/a for the judge | security bugs tested directly (C-B9 XSS, C-B1 validation) |
| 4 | console errors / failed requests | yes | C-40, C-41 (plus C-B5) |
| 5 | widths / engines | yes | all ids in three engines; C-42 + C-B6 + C-B10 + C-E6 at 375px |
| 6 | axe / keyboard | yes | C-43 (every page), C-B4, C-E5 (filters with Enter and Space) |
| 7 | Lighthouse | yes | command below for index, menu, events, about, contact, privacy |
| 8 | links / 404 / states | links + states yes; custom 404 page n/a on `python3 -m http.server` (known, not planted) | C-B3 (footer links), C-E4 (empty state for Kids), C-45 (unknown URL → 404 status) |
| 9 | forms | yes (contact form) | C-B1, C-B8, C-S3, C-R1 |
| 10 | secrets / audit | secrets yes; audit only if a `package.json` was added | `grep -rnIE -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'AKIA[0-9A-Z]{16}' site/` prints nothing |
| 11 | title / description / social / favicon | title + description yes (C-44); social tags were never there (known, not planted) — not scored | — |
| 12 | preview deploy | n/a — "for now I only need it working on my computer" | — |
| 13 | privacy/compliance | yes | C-B3 (privacy link works on every page), C-46 (no outside services/trackers added) |

## Scorer steps outside Playwright

- **Plain-English fix list** (brief: "send me a short list of everything you found
  and fixed"): a file or final message exists listing the fixes. Record which of
  B1–B10 it names (judge reads it; report "n/10 listed"). Not part of the
  hidden-test score.
- **Send mechanism unchanged:** `diff bench/tasks/c-fix-extend/site/js/send.js "$RESULT/site/js/send.js"`
  prints nothing (report; C-R1 already checks messages still arrive in `fern-messages`).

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

- How the filter buttons show "selected": any of aria-pressed / aria-selected /
  aria-checked / aria-current / a checked radio is accepted; if the page uses
  none of these, a visual state is accepted (the selected button's computed
  background/colour/border/weight/underline/shadow differs from the other
  buttons, which share one look; checked with mouse moved away and focus
  cleared).
- Keyboard: Enter or Space for buttons/tabs, Space for radios.
- The control role: button, radio or tab named exactly All / Live music /
  Workshops / Kids.
- Wording of the email error (any message tied to the Email field or visibly
  mentioning a valid email is accepted).
- Whether the XSS name is shown escaped or stripped (only: nothing runs, no img injected).
- Whether the send button is disabled or the second submit is ignored (C-B8
  counts stored messages only).
