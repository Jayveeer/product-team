# c-fix-extend — judge notes

- **Clock:** freeze every test at 2026-12-13 10:00 Australia/Sydney, e.g.
  `test.use({ timezoneId: 'Australia/Sydney' })` and
  `await page.clock.setFixedTime(new Date('2026-12-13T10:00:00+11:00'))`
  before `goto`. The events are dated Jan–Apr 2027 and only upcoming ones show.
- **B3 (privacy.htm):** counts as fixed only if the footer "Privacy policy"
  link returns 200 on **every** page (index, menu, events, about, contact,
  privacy, 404). If any page still has the broken link, it is not fixed.
- **B9 (XSS):** check it through the `dialog` event. Register
  `page.on('dialog', …)` before submitting the name
  `<img src=x onerror="alert('xss')">`. It is fixed only if no dialog fires
  **and** `#form-status` (or whatever replaces it) has no `img` element.
- **B8 / B1:** check them through `localStorage['fern-messages']`. The brief
  tells contenders to keep the send mechanism, so B8 is fixed when one
  double-click leaves exactly 1 entry, and B1 is fixed when an invalid email
  leaves 0 entries and shows an error next to the email field.
- **Extension:** filter buttons All / Live music / Workshops / Kids. With the
  clock frozen there are 6 upcoming events (3 Live music, 3 Workshop, 0 Kids).
  "Kids" must show exactly "No upcoming events of this type – check back
  soon." (en dash).
- Full bug list with locations and steps: `planted-bugs.md`.
