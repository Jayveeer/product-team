# The finish line

A site is production ready only when each item is proven by a command run in
this job, or the approved plan says why it does not apply. On an existing site,
problems saved in `.product-team/baseline.txt` before the build are reported,
not blocking.

| # | Item | Proof |
|---|---|---|
| 1 | Every acceptance criterion has a passing browser test | `AC-n` tests, 3 engines |
| 2 | Lint, types and unit tests pass | pt-verify `npm ...` |
| 3 | No open Critical or Important finding | findings list |
| 4 | No console errors or failed requests | kit |
| 5 | Works at 375, 768 and 1440px in the Safari, Chrome and Firefox engines | kit, tester |
| 6 | WCAG 2.1 AA: axe clean, keyboard works | kit, tester |
| 7 | Lighthouse mobile: 90 / 95 / 95 / 90 or better | pt-verify |
| 8 | Links work; helpful 404; loading, empty and error states | kit, tester |
| 9 | Forms: clear errors, no double submit | tester |
| 10 | No secrets in code, no high-risk packages shipped | pt-verify |
| 11 | Titles, descriptions, social tags, favicon | kit |
| 12 | Smoke tests pass on the preview and the live site | `@smoke` |
| 13 | Privacy and compliance notes handled | tester, lead (pt-security when used) |
