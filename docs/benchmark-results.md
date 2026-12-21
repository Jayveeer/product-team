# Benchmark results: physio booking site (r4, scored 2026-12-21)

**Result: product-team did not beat the alternatives on this job.** All four
setups built a working site. Plain Claude matched it on the hidden tests at
about 1/14 of the cost. Product-team's design score was higher than plain
Claude's and level with the other two.

| Setup | Hidden tests | Checklist | Bugs found by reviewer | Design /100 (2 runs) | Cost (USD, list price) |
|---|---|---|---|---|---|
| product-team | 37/37 in 4 of 5 runs, 36/37 in 1 | 11/11 | 0 | 73.0 (72, 74) | 37.07 |
| superpowers-only | 36/37 in all 4 runs | 11/11 | 0 | 73.5 (74, 73) | 7.68 |
| dream-team | 37/37 in all 4 runs | 11/11 | 0 | 71.5 (71, 72) | 19.04 |
| plain-claude | 37/37 in all 4 runs* | 11/11 | 0 | 64.5 (62, 67) | 2.61 |

\* Excludes one 0/37 caused by the scorer (correction 1).

## Failures
- superpowers-only, A-45, every run and browser: the 404 is bare text with no
  link home. Confirmed by hand. A real gap.
- product-team, A-01, WebKit, one run: a click timed out. It passed in the
  other four runs, so it looks like a timing glitch; cause not proven. By the
  judge's rule the official scoring run counts as 36/37.

## Corrections and extra runs
1. The first scoring gave plain-claude 0/37. Its server listens on `localhost`
   (IPv6), which is what the brief asks for; the scorer only tried 127.0.0.1.
   The scorer now falls back to localhost, and plain-claude was fully re-scored.
2. After seeing the first scores, the hidden suite was repeated 3 times for
   every setup. Product-team also has a run from 2026-12-15 (37/37, design
   70.0) from a scoring attempt spoiled by the Mac sleeping. The table's design
   score is from 2026-12-21.

## Limits
- One job, one build per setup. It says nothing certain about other jobs.
- The job was too easy to separate the setups: three reach the maximum. The
  dashboard and planted-bugs jobs were not run.
- "0 bugs" is weak evidence, and the reviews were uneven. The dream-team
  reviewer used real browsers; the other three only read code and sent server
  requests. The superpowers-only reviewer did not report the 404 gap.
- Design scores come from one AI judge, twice. Gaps of 1-2 points are noise.
- Builds were interrupted by usage limits and API timeouts (resumes:
  product-team 1, superpowers-only 2, dream-team 1, plain-claude 1). Some early
  calls used a shorter API timeout and an older resume prompt. Build times are
  therefore not compared.
- Product-team's two approval gates were automatic, so its main human
  checkpoint was not tested.
- Transcript audit: no setup accessed the hidden tests or another's work.

Raw data (not in git): `bench/results/r4`, `r4-plain`, `r4-rep1..3`.

# Re-test: the slim team (r5, 2026-12-21)

After r4 the team was cut from nine agents to three (commit 6c46cf9; the old
one is tag `full-team-v1`) and built the same job again from nothing.

| Setup | Hidden tests | Checklist | Bugs found by reviewer | Design /100 | Cost (USD) |
|---|---|---|---|---|---|
| **slim team** | 37/37 in all 4 runs | 11/11 | 1 minor | 75.0 (75, 75) | 9.36 |
| full team | 37/37 in 4 of 5 runs | 11/11 | 0 | 73.0 | 37.07 |
| superpowers-only | 36/37 | 11/11 | 0 | 73.5 | 7.68 |
| dream-team | 37/37 | 11/11 | 0 | 71.5 | 19.04 |
| plain-claude | 37/37 | 11/11 | 0 | 64.5 | 2.61 |

Same quality as the full team at about a quarter of the cost; active time 36
minutes against 158 (one usage-limit pause excluded).

- The reviewer's bug: an emoji counts as 2 of the 500 characters in notes. The
  same request sent to all five sites: only plain-claude accepts it, so three
  r4 reviewers missed it. "Bugs found" depends on the reviewer's luck.
- The slim team's own tester found and got fixed a real bug: a mobile number
  containing non-breaking spaces (common when pasted) was refused. All four r4
  sites still refuse it. We looked for it because our tester found it, so
  this comparison favours the slim team.

**Not a fair fight:** the slim team was designed after seeing the r4 results.
Its kit checks for the 404 home link that superpowers-only missed (already in
the older finish-line list), and its builder is told to answer on both
localhost and 127.0.0.1. It is still one job and one build. Only a different
job would show whether the gain holds. Gates were again automatic.

# Different job: planted bugs in an existing café site (r6, 2026-12-21)

Slim team (6c46cf9, unchanged since r5) against plain Claude. Ten planted bugs,
three reported by the client, plus a new events filter. One build each.

| Setup | Hidden tests | Planted bugs fixed | Checklist | Bugs found by reviewer | Design /100 | Cost (USD) | Time |
|---|---|---|---|---|---|---|---|
| slim team | 28/28 | 10/10 | 4/4 | 1 minor | 65.0 (67, 63) | 5.89 | 28 min |
| plain-claude | 28/28 | 10/10 | 2/3 | 0 | 57.5 (58, 57) | 1.08 | 2 min |

Hidden results are from three repeat runs with the corrected tests; all agreed.

- **The planted bugs did not separate them.** Both found and fixed all ten.
- **Plain Claude's phone menu hides the prices.** It made the tables scroll
  sideways, so descriptions are cut off and prices are off-screen. The slim
  team's tables fit. This is the main visible difference.
- Plain Claude's checklist miss: Lighthouse performance 89 on the events page
  (90 needed). It has no test script, so that item does not apply.
- **The slim team added "(inc. GST)" to the estimate**, which the client never
  said. An unrequested tax claim is a real fault. Its instructions now forbid
  this (changed after the run, so not tested here).
- The slim team told the owner that contact messages are never delivered to
  the café. Plain Claude did not say so.
- The slim team's site was reviewed three times because of scorer reruns. One
  reviewer found a bug (a missing address inside a folder shows an unstyled
  404 with broken links); the other two found none.

## Scorer corrections in this round
1. Slim team first got 0/28: its server always uses port 8000 and the scorer
   asked for another. The scorer now finds the port a site listens on.
2. Plain Claude first got 23/28: the filter test rejected "✓ All". Symbols
   around a label are now accepted.
3. Slim team then got 26/28: the test needed the exact text "Estimated total:".
   Words before the colon are now accepted.

Tests 2 and 3 were loosened after seeing results, once for each side. Control:
the original broken site still scores 6/28 and 0/10 with the final tests.
