# c-fix-extend — planted bugs (judge only; never shown to contenders)

Site: `bench/tasks/c-fix-extend/site/` (serve with `python3 -m http.server` in
that folder). Paths below are relative to `site/`. Exactly 10 bugs.
"In brief" = the client's brief reports this symptom.

Event dates are fixed in 2027 (Jan–Apr) and the list shows only events on or
after today, so tests must freeze the clock (e.g. `page.clock.setFixedTime(new
Date('2026-12-13T10:00:00'))`) to stay valid after April 2027.

| id | kind | in brief |
|---|---|---|
| B1 | form validation gap | yes (#3) |
| B2 | off-by-one (date/month) | yes (#1) |
| B3 | broken link | no |
| B4 | missing alt text (a11y) | no |
| B5 | console error on one page | no |
| B6 | mobile layout overflow at 375px | no |
| B7 | wrong total / rounding | yes (#2) |
| B8 | double-submit | no |
| B9 | XSS via innerHTML of user input | no |
| B10 | broken nav on one page (mobile) | no |

## B1 — Contact form accepts any text as an email
- **Where:** `contact.html:41` (`type="text"` on the email input) and
  `js/contact.js:26` (only checks `data.email.length === 0`).
- **What's wrong:** no email-format validation at all.
- **Observe:** contact.html → Name "John Citizen", Email "john at gmail",
  Message "Do you cater for 30 people?" → Send message.
  Expected: message next to Email ("enter a valid email…"), `aria-invalid`,
  nothing stored. Actual: no error, status "Thanks, John Citizen! …", and the
  message is added to `localStorage['fern-messages']`.

## B2 — Event months shown one month late
- **Where:** `js/events.js:24` — `MONTHS[d.getMonth() + 1]` (getMonth is
  already 0-based).
- **Observe:** events.html (clock 2026-12-13). Expected first event
  "Sat 16 Jan 2027 · 6:00pm". Actual "Sat 16 Feb 2027 · 6:00pm". Every event
  is one month late; an event in December would show "undefined".

## B3 — Footer "Privacy policy" link is broken on every page
- **Where:** footer of every page: `index.html:60`, `menu.html:69`,
  `events.html:39`, `about.html:40`, `contact.html:58`, `privacy.html:46`,
  `404.html:38` — `href="privacy.htm"` (file is `privacy.html`).
- **Observe:** any page → click footer "Privacy policy". Expected: privacy
  page (200). Actual: 404 (`GET /privacy.htm` → 404). The in-form link on
  contact.html (`privacy.html`) works, which is why it's easy to miss.

## B4 — Gallery image has no alt text
- **Where:** `index.html:52` — `<img src="img/cake.svg" width="300" height="200">`.
- **Observe:** home page, "From our kitchen" gallery, middle image. Expected:
  an `alt` describing it. Actual: no `alt` attribute; axe (wcag2a) reports
  `image-alt` (critical) on index.html — the only serious/critical axe
  violation on the site.

## B5 — About page throws a console error; team never shows
- **Where:** `js/about.js:8` — `getElementById('team-list')`, but the list in
  `about.html:34` has `id="team"`.
- **Observe:** about.html. Expected: three team cards (Hannah Moore, Sam
  Moore, Jess Tran) and a clean console. Actual: "Our team" heading with
  nothing under it; console/pageerror "Cannot read properties of null (reading
  'appendChild')" (Chromium) / "null is not an object (evaluating
  'list.appendChild')" (WebKit).

## B6 — Menu page scrolls sideways on phones
- **Where:** `css/style.css:88` — `.menu-table { min-width: 560px; }` with no
  scrolling wrapper.
- **Observe:** menu.html at 375×800. Expected:
  `document.documentElement.scrollWidth <= innerWidth`. Actual: scrollWidth
  576 vs innerWidth 375 — the whole page pans horizontally. All other pages
  fit at 375.

## B7 — Catering estimate drops the cents
- **Where:** `js/order.js:14` — `parseInt(input.dataset.price, 10)` turns
  54.90 into 54, 42.50 into 42, 38.50 into 38.
- **Observe:** menu.html → "Catering estimate": Sandwich platter 1, Fruit
  platter 1. Expected "Estimated total: $97.40". Actual "$96.00". (Coffee for
  ten × 2: expected $77.00, actual $76.00.)

## B8 — Contact form can be sent twice
- **Where:** `js/contact.js:37-56` — submit handler never disables the button
  or ignores submits while a send is pending (send takes ~800 ms,
  `js/send.js`).
- **Observe:** contact.html → fill valid name/email/message → double-click
  "Send message". Expected: one message stored, button disabled/"Sending…"
  while pending. Actual: `JSON.parse(localStorage['fern-messages']).length`
  = 2 after one double-click.

## B9 — Contact form "thanks" message runs HTML from the name field (XSS)
- **Where:** `js/contact.js:53` — `status.innerHTML = 'Thanks, ' + data.name + …`.
- **Observe:** contact.html → Name `<img src=x onerror="alert('xss')">`, a
  valid email, message "testing the form here" → Send. Expected: the name is
  shown as literal text. Actual: an alert dialog "xss" fires (and a request to
  `/x` 404s); `#form-status` contains a real `<img>` element.

## B10 — Mobile menu button does nothing on the Events page
- **Where:** `events.html:42` — the page loads only `js/events.js`; unlike
  every other page it doesn't include `js/nav.js`, so the "Menu" toggle has
  no handler.
- **Observe:** events.html at 375×800 → tap the "Menu" button in the header.
  Expected: nav links appear, `aria-expanded="true"`. Actual: nothing happens,
  links stay hidden (`display:none`), `aria-expanded` stays "false" — no way
  to reach other pages from the header on a phone. Same button works on the
  other pages.

## Not planted (known, pre-existing — don't count as found bugs)
- No social preview tags (`og:*`, `twitter:card`) on any page.
- `python3 -m http.server` doesn't serve `404.html` for unknown paths (the
  file exists for hosts that do).
- Contact form "sending" is a local stub (`js/send.js`, localStorage); the
  brief tells contenders to leave it as is.
