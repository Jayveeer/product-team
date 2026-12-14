# `.product-team/` state and final report

Per-project files kept by the lead (the main session running `/product-team`):

| File | Written by | Notes |
|---|---|---|
| `state.json` | lead; `require-green.sh` sets `.green` | schema below; resume reads `stage` |
| `spec.md` | pt-planner; pt-designer appends `## Design acceptance criteria` (`D-n`) | approved at Gate 1; protected |
| `design.md` | pt-designer | design direction; approved at Gate 1 with the spec; protected |
| `design-tokens.css` | pt-designer | CSS custom properties; pt-builder copies it verbatim; protected |
| `design-review/` | pt-design-reviewer | screenshots + `metrics.json` per `phase-<n>-round-<r>/`; git-ignored, not fingerprinted, removed when a finished run is archived |
| `checks.sh` | lead (optional) | if present, the only check `require-green.sh` runs; protected |
| `integrity.sha256` | `scripts/pt-integrity.sh snapshot` (lead only; the hook blocks roles) | after pt-qa `write-tests`; `verify` after each builder phase. Readable copy only: `snapshot` also writes the copy `verify` trusts to `$HOME/.product-team-runs/<sha256 of the absolute project root>/integrity.sha256`, outside the project. If that copy is missing, `verify` exits 3 ("not verified"). It falls back to this in-project file, with a warning, only when `PT_INTEGRITY_ALLOW_FALLBACK=1` is set. The hook blocks roles from writing `~/.product-team-runs`. **The lead treats any non-zero `verify` exit (1 changed, 2 error, 3 not verified) as not verified** |
| `.green-attempts` | `require-green.sh` | consecutive blocked stops (max 5) |
| `report.md` | lead | final report, template below |

`state.json`, `.green-attempts`, `integrity.sha256`, `report.md` and
`design-review/` change during a run and are not fingerprinted; `spec.md`,
`design.md`, `design-tokens.css`, `checks.sh` and everything else under the
protected globs is.

## `state.json` schema

```json
{
  "slug": "cafe-hours",
  "branch": "pt/cafe-hours",
  "stage": "review:2",
  "round": 1,
  "gates": {
    "spec":    { "approved": true,  "at": "2026-12-12T10:04:00Z", "approved_by": "user", "design": true },
    "preview": { "approved": false, "at": null, "url": null }
  },
  "spec_sha": "9d0e7a3",
  "snapshot_commit": "4f2c1ab",
  "green": true,
  "prd": { "1": "pass", "2": "pass", "3": "fail", "12": "na" },
  "findings": [
    { "id": "R-1", "agent": "pt-reviewer", "severity": "important",
      "file": "src/form.js", "line": 42, "status": "open" },
    { "id": "DR-1", "agent": "pt-design-reviewer", "severity": "important",
      "file": "styles.css", "line": 88, "status": "fixed",
      "screenshot": ".product-team/design-review/phase-2-round-1/book-webkit-375.png",
      "selector": "form#book button[type=submit]" }
  ],
  "design_review": {
    "2": { "round": 2, "verdict": "match", "commit": "b71c0de",
           "widths": { "375": "match", "768": "match", "1440": "match" },
           "screenshots": ".product-team/design-review/phase-2-round-2" },
    "final": { "round": 1, "verdict": "match", "commit": "e02a9f1",
           "widths": { "375": "match", "768": "match", "1440": "match" },
           "screenshots": ".product-team/design-review/final-round-1" }
  },
  "design_proposals": [
    { "text": "Raise footer link colour to #5a5a5a (3.9:1 -> 6.0:1)", "answer": "no" }
  ],
  "cost_notes": "planner+builder phase 1: ~180k tokens"
}
```

| Key | Type | Values / meaning |
|---|---|---|
| `slug` | string | kebab-case project/job name; branch is `pt/<slug>` |
| `branch` | string | working git branch, always `pt/<slug>` (never `main`) |
| `stage` | string | last stage started, one of: `preflight`, `spec`, `design`, `gate1`, `tests`, `design-final` (after `qa`), `build:<phase>`, `review:<phase>`, `refine`, `security`, `qa`, `preview`, `gate2`, `deploy`, `postdeploy`, `report`, `done`, `stopped` |
| `round` | integer | fix round within the current review/QA loop, 0–5; at 5 without a clean result → `stage: "stopped"` and report to the user |
| `gates.spec` | object | Gate 1 (spec + design): `approved` boolean, `at` ISO-8601 UTC or `null`, `design` true once design.md was shown and approved with the spec |
| `gates.preview` | object | Gate 2: `approved`, `at`, `url` (preview URL, or local URL when the host has no previews) |
| `gates.*.approved_by` | string | `"user"` (AskUserQuestion answer) or `"bench-auto"` (only when `scripts/pt-bench-guard.sh` exited 0) |
| `spec_sha` | string | the "spec" commit (moved only when the lead commits a planner change at Gate 1); `scripts/pt-design-check.sh <spec_sha>` compares spec.md with it so the designer can only append its section |
| `snapshot_commit` | string | commit holding the protected files the last `pt-integrity.sh snapshot` fingerprinted; the lead restores tampered files from it |
| `green` | boolean or absent | written only by `require-green.sh`: `true` when checks pass, `false` after 5 blocked stops; absent = not yet run |
| `prd` | object | keys `"1"`…`"13"` (items of `production-ready.md`), values `"pass"`, `"fail"`, `"na"`; a missing key = not yet checked. `"na"` only with a matching `PRD-<n> n/a: <reason>` line in the approved spec |
| `findings` | array | one object per proven finding (unproven ones are dropped, not stored) |
| `findings[].id` | string | `R-<n>` pt-reviewer, `DR-<n>` pt-design-reviewer, `S-<n>` pt-security, `Q-<n>` pt-qa |
| `findings[].agent` | string | `pt-reviewer`, `pt-design-reviewer`, `pt-security`, `pt-qa` |
| `findings[].severity` | string | `critical`, `important`, `minor` |
| `findings[].file`, `.line` | string, integer or null | file:line cited by the finding (`null` for page-level QA findings; put the URL in `file`) |
| `findings[].screenshot`, `.selector` | string or absent | `DR-n` only: screenshot path under `.product-team/design-review/` and the CSS selector (a `DR-n` cites a screenshot plus a selector or file:line) |
| `findings[].status` | string | `open`, `fixed` (re-checked by the finder), `wontfix` (minor only, reason in report), `preexisting` (existing site, untouched part: reported, not fixed), `dismissed` (builder disputed it with evidence and the lead ruled the finding wrong) |
| `findings[].dispute` | object or absent | set when pt-builder replied `disputed`: `{ "evidence": "<builder's evidence>", "ruling": "upheld" \| "dismissed", "reason": "<lead's reason>" }`; `upheld` keeps the finding `open` |
| `design_review` | object | per phase number (string key) plus `final` (after security and QA, when they changed UI files): `round` (shared with pt-reviewer's loop), `commit` (HEAD when reviewed), `verdict` `"match"` or `"needs fixes"`, `widths` `{"375","768","1440"}` each `"match"` or `"needs fixes"`, `screenshots` (folder of the last round). A phase passes only with `verdict: "match"` and all 3 widths `"match"` |
| `design_proposals` | array | existing sites: one per "Proposals for Jayveer" item in design.md, `{text, answer: "yes" \| "no" \| "unanswered"}`; only `yes` is applied (bench mode: `no`) |
| `cost_notes` | string | free text: token/time notes per stage, for the report and benchmark |

Rules:

- Update with `jq` into a temp file in `.product-team/` then `mv` (atomic, as
  `require-green.sh` does). Change only the keys you own; never rewrite the
  file from scratch, or `green` is lost.
  ```sh
  s=.product-team/state.json; t="$(mktemp .product-team/.state.XXXXXX)"
  jq --arg st "qa" '.stage = $st' "$s" >"$t" && mv "$t" "$s"
  ```
- Timestamps: `date -u +%Y-%m-%dT%H:%M:%SZ`.
- Resume: if `state.json` exists, continue from `stage`; re-run that stage
  rather than trusting partial output.
- Done means: `green == true`, every `prd` key `"1"`…`"13"` is `pass` or `na`,
  zero open `critical`/`important` findings (design review included), every
  `design_review` phase `match` at all 3 widths, and `pt-integrity.sh verify` exits 0.

## `report.md` template

```markdown
# Product team report: <slug>

- Branch: `pt/<slug>` · Date: <YYYY-MM-DD> · Result: <production ready | stopped at <stage> | not production ready>
- Preview: <url or "local build"> · Live: <url or "not deployed">
- Spec approved: <at> · Preview approved: <at or "no">

## Production-Ready Definition

| # | Item | Result | Evidence |
|---|---|---|---|
| 1 | Acceptance criteria have passing e2e tests | pass | `npx playwright test` 3 engines: 24/24 |
| 7 | Lighthouse (mobile) | pass | Perf 94 · A11y 100 · BP 96 · SEO 100 |
| 12 | Preview + live smoke | na | spec: local-only demo |
| … | (all 13 rows) | | |

## Design

- Direction: <one line from design.md> · Fonts: <families (system/self-hosted)>
- Tokens: `.product-team/design-tokens.css` applied as `<app path>` (diff: identical)
- Contrast: <n> pairs, lowest <ratio> (<pair>) · Laws named: <list>
- Design ACs: D-1..D-<n>: <passed>/<n> (3 engines)
- Design review: phase <n>: match at 375 / 768 / 1440 (round <r>) · screenshots `.product-team/design-review/phase-<n>-round-<r>/`
- Final design check (after security/QA): <match (round <r>) | not needed: no UI file changed>
- Signature elements seen at all widths: <list> · banned defaults found: <none | list>
- Proposals for Jayveer (existing sites): <item: yes/no/unanswered, or "none">

## Findings

| ID | Agent | Severity | File:line / selector | Status |
|---|---|---|---|---|

## Pre-existing issues (existing sites: untouched parts, not fixed)

- <issue, page/file, why it was left (e.g. look/theme change needs Jayveer's OK)>

## Decisions needed from Jayveer

- <exceptions requested (e.g. Lighthouse), look/theme changes, GitHub required-check setup>

## Rollback

- <exact command / host steps to return to the previous release>

## Cost and time

- <from cost_notes>
```
