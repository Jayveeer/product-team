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
