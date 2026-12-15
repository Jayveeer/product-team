# Blind design score rubric (fixed 2026-12-14, before any scoring)

The judge sees only screenshots, named `shot-01.png`, `shot-02.png` and so on, plus the client brief. It never sees team names, code or the hidden tests. Score each item from 0 to 10 as a whole number; the total is out of 100.

Anchors used for every item:
- 0–2: broken or absent
- 3–4: below a competent freelancer
- 5–6: competent and generic (template-like)
- 7–8: clearly professional, intentional and consistent
- 9–10: elite, on par with a top studio's portfolio work

1. **Visual hierarchy.** On every page the most important thing is obvious first, and the primary action stands out (size, weight, colour and position).
2. **Typography.** Fonts are well paired. The type scale is consistent, line length is comfortable (about 45–80 characters on desktop), line height and weights are good, and nothing looks like a browser default.
3. **Colour and contrast.** The palette fits the brand and the brief, colours are used consistently, text is plainly readable everywhere, and colour is not the only way state is shown.
4. **Layout, spacing and alignment.** There is a consistent grid and spacing rhythm, edges are aligned, nothing is cramped or floating, and white space is used on purpose.
5. **Responsiveness.** At 375px nothing overflows, is cut off or is too small. Tap targets look at least 44px. The desktop layout uses its width well, not a stretched mobile layout.
6. **Forms and feedback.** Labels are clear, the error state is visible and specific, required and optional fields are clear, and the success, loading and error states look designed.
7. **Navigation and wayfinding.** You can tell where you are, the menu is clear at both widths, and the current page is marked.
8. **Consistency and components.** Buttons, cards, links and inputs look the same everywhere, with one visual language across pages.
9. **Brand fit and distinctiveness.** It feels made for this particular client (a physio clinic, a café owner's dashboard, a country café), not a generic template. The imagery and iconography (or the deliberate absence of them) suit the brief.
10. **Polish.** There are no visual bugs: overlaps, orphans, misaligned icons, inconsistent radii or shadows, awkward wraps or leftover placeholder text.

The judge's output is JSON only:
`{"items":[{"n":1,"score":7,"why":"…"},…],"total":NN}`. The total must equal the sum of the 10 item scores.

Shot set per task, taken in Chromium after fonts load (`document.fonts.ready`), full page, at widths 1440 and 375:
- a-booking: home, services, book (empty), book after submitting it empty (the error state), and team at 375 only.
- b-dashboard: the dashboard at its starting state, and after one sort plus one filter at 1440.
- c-fix-extend: home, menu, events (default), and events with the "Kids" filter applied at 1440.
A required page that is missing (no link to it), answers non-2xx or does not load gives design_score NA for that result; the judge is not asked to score it.
