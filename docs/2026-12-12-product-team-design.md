# Product Team — design

> **Historical.** This is the original design, for a team of seven to nine
> agents. The benchmark showed that team cost far more without better results,
> so it was cut to the current one. See [benchmark-results.md](benchmark-results.md)
> and the tag `full-team-v1`.

Date: 2026-12-12 · Status: draft for approval

## Intent and why

Jayveer is a freelancer who builds websites and web apps for clients (static
demos, apps on Render/Vercel, an Australian client site with privacy rules).
They want a team of Claude Code agents that takes any product from brief to live,
and makes sure it **passes QA with almost no bugs and is production ready**.
Quality matters more than usage cost or speed.

They also want the team to be **better than what is available online**
(Superpowers alone, gstack, community dev-team packs). Nobody can promise that in
advance, so the design includes a head-to-head benchmark that proves it, and the
team is not "done" until it wins that benchmark.

## Goals

1. One command (`/product-team <brief or path>`) runs the whole lifecycle:
   plan → build → review loops → redundancy cleanup → security → QA → preview
   deploy → production deploy → post-deploy check.
2. A product only counts as finished when it meets the **Production-Ready
   Definition** (below). The team keeps looping until it does, or stops and
   reports exactly what is blocking.
3. Quality is enforced by things the model cannot skip (hooks, tool limits,
   CI checks), not only by instructions.
4. Every agent file is written by us and readable by Jayveer. No third-party
   agent code runs.
5. Proven better: wins the benchmark (below) against the alternatives.

## Non-goals

- Replacing Jayveer's final look before production. Two human checkpoints stay:
  approving the spec, and a ~10-minute look at the preview site before go-live.
- Mobile native apps, games, data pipelines. Websites and web apps only (v1).
- Cheapness. Usage cost is reported, not minimised.

## Anti-goals (failure even if it "works")

- An agent marks something done that has not been verified by running it.
- A test is weakened, skipped or deleted to make it pass.
- Code or client data sent to a third-party AI or telemetry service without
  Jayveer's say-so (Australian client: Privacy Act, APP 8).
- Anything runs with permission checks turned off (`--dangerously-skip-permissions`
  / bypass mode).
- Production is deployed without Jayveer's OK.
- Visual or theme changes Jayveer didn't ask for.

## Constraints

- Claude Code on macOS; agents live at user level (`~/.claude/agents/`,
  `~/.claude/skills/product-team/`) so they work in every project.
- Names must not clash with installed skills (`develop-team`, `review-team`,
  `ship`). All our agents are prefixed `pt-`.
- Built on Superpowers (already installed): reuse its TDD, worktree and
  verification skills rather than re-writing them.
- Uses standard subagents + `SendMessage` (stable), not experimental Agent Teams.
- Browser: both. Obscura for quick looks and screenshots (Jayveer's standing
  preference; confirm odd renders in WebKit). Playwright with WebKit, Chromium
  and Firefox for the saved tests and the pass/fail verdict; axe and Lighthouse
  run in Chromium.
- Existing sites: everything the team builds or changes must meet the full
  Production-Ready Definition. Problems found elsewhere go in a report for
  Jayveer. Look/theme changes are never made without his OK (this overrides the
  contrast rule for untouched parts of the site).
- Projects vary: plain HTML/JS, app auto-deploying to Render,
  Vercel. Deploy step must detect and adapt, and support "no deploy" (local demo).

## Approaches considered

| | Approach | Trade-off |
|---|---|---|
| **A (chosen)** | Our own role agents on top of Superpowers, standard subagents, hard gates via hooks | Full control, works today; ~1 day to build + benchmark |
| B | Same roles on experimental Agent Teams (shared chat + task list) | Closest to "agents talking", but experimental, file-overwrite and no-resume issues hurt reliability |
| C | Harden a community pack (e.g. dream-team) | Fastest start; stranger's unproven code, refitting it costs more than writing ours |

Jayveer picked **A** (2026-12-12). Role files are written so they can later move
to Agent Teams once it is stable.

## The team

The main Claude session is the **lead**: it runs `/product-team`, keeps the
shared state file, hands work to each agent, and enforces gates. Agents report
back to the lead; agents that must coordinate directly (reviewer ↔ builder during
fix rounds) use `SendMessage`.

| Agent | Job | Can | Cannot |
|---|---|---|---|
| `pt-planner` | Turns brief into a one-page spec: pages, features, acceptance criteria (each testable), data/privacy notes, deploy target | Read project, web search | Edit code |
| `pt-builder` | Implements the spec test-first (Superpowers TDD), in a git worktree, phase by phase | Edit source, run commands | Edit `tests/e2e/`, the spec, or CI config |
| `pt-reviewer` | Skeptic code review. Every finding must cite file:line and a reason or repro; unproven findings are dropped. Severity: Critical / Important / Minor | Read, run tests | Edit anything |
| `pt-refiner` | Redundancy cleanup: duplicate code, dead code, over-complex parts. Behaviour must not change (all tests stay green) | Edit source | Edit tests, change behaviour |
| `pt-security` | Secrets, dependency vulnerabilities, input validation, auth, headers; privacy/compliance flags (AU Privacy Act when relevant) | Read, run audit tools | Edit anything |
| `pt-qa` | Uses the running site like a user: every acceptance criterion, desktop + mobile, accessibility, speed, console errors, broken links. Writes the saved end-to-end test suite | Browser tools, write `tests/e2e/` | Read or edit app source |
| `pt-release` | Preview deploy, smoke tests on preview, asks Jayveer, production deploy, post-deploy check, rollback instructions | Deploy commands | Deploy to production without Jayveer's OK |

### Flow

```
brief → pt-planner → [GATE 1: Jayveer approves spec]
      → pt-qa writes e2e tests from acceptance criteria (they fail: nothing built)
      → loop per phase:
           pt-builder builds → hooks: lint + types + unit tests must pass
           pt-reviewer reviews → Critical/Important? → back to builder (via SendMessage)
           (repeat until clean; after 5 rounds, stop and report to Jayveer)
      → pt-refiner cleanup → all tests still green
      → pt-security → findings → builder fixes → re-check
      → pt-qa full pass against Production-Ready Definition → failures → builder
      → pt-release preview deploy + smoke → [GATE 2: Jayveer looks, says OK]
      → production deploy → post-deploy check → final report
```

QA writing the e2e tests **before** the build, and the builder being unable to
edit them, is the key anti-cheating rule: the builder can only make them pass by
making the product work.

### Hard gates (enforced, not just asked for)

- **Stop/SubagentStop hook**: builder cannot finish while lint, type-check or
  tests fail.
- **Tool limits** in each agent file (`tools:` list) and **deny rules** for
  `tests/e2e/**`, the spec and CI config on the builder.
- **Reviewer, security, QA have no Edit/Write on source**, so they can't "fix"
  things quietly and hide them.
- **Production deploy** command requires a human confirmation step.
- **State file** (`.product-team/state.json`) records each stage's result so a
  crashed run can resume and the final report is traceable.
- **CI**: the e2e suite becomes a required check in the project's GitHub repo
  (when it has one), so future changes are protected too.

## Production-Ready Definition (the finish line)

A product is production ready only when all of these hold, checked by running
them, not by reading code:

1. Every acceptance criterion in the spec has a passing end-to-end test.
2. Unit tests, lint and type-check pass.
3. No Critical or Important review or security findings open.
4. Zero console errors and zero failed network requests on every page.
5. Works at 375px (phone), 768px and 1440px widths; in the Safari (WebKit),
   Chrome and Firefox engines.
6. Accessibility: no serious/critical axe violations; keyboard navigation works;
   WCAG 2.1 AA colour contrast.
7. Lighthouse (mobile): Performance ≥ 90, Accessibility ≥ 95, Best Practices ≥ 95,
   SEO ≥ 90. (Builder may request a documented exception from Jayveer.)
8. No broken links; a 404 page; loading, empty and error states for every data view.
9. Forms: validation, clear error messages, no double-submit.
10. No secrets in code; dependency audit has no high/critical issues.
11. Page titles, meta description, social preview tags, favicon.
12. Preview deploy passes the smoke suite; after production deploy, the same
    smoke suite passes against the live URL.
13. Privacy/compliance notes from the spec are handled (e.g. AU client: data
    location, privacy policy link, consent for marketing email).

Projects can switch off items that don't apply (e.g. #12 for a local-only demo
like a browser-storage tool) in the spec, with a stated reason.

## Benchmark (proving "better")

- **Contenders**: (1) our team, (2) Superpowers alone, (3) one strong community
  pack (dream-team or ai-crew, whichever reads safest after a code read), (4)
  plain Claude Code as baseline. gstack optional (it sends code to a second AI by
  default; only run on the benchmark projects, never client code).
- **Tasks**: 3 small website jobs written by us, e.g. (a) a booking/contact site
  with a form, (b) a small dashboard reading JSON with filters, (c) fix-and-extend
  an existing buggy site with ~10 planted bugs.
- **Hidden judge**: for each task we write a hidden test suite + checklist
  (the Production-Ready Definition) *before* running anything; no contender sees it.
- **Score**: planted bugs caught, hidden tests passed, Production-Ready items met,
  bugs a fresh reviewer finds afterwards, usage cost, time.
- **Win condition**: our team scores highest on hidden tests and escaped bugs on
  all 3 tasks. If not, we study the losses, improve the agents, and re-run.
  Results are written up for Jayveer.

## Tools to install (only after approval, each one read first)

- Playwright test runner + browsers (WebKit, Chromium, Firefox) for the saved
  e2e suite; Playwright's own test-agent prompts used as reference for `pt-qa`.
- axe-core (accessibility) and Lighthouse CLI (speed/quality scores).
- Anthropic's official `code-review` and `security-guidance` plugins (optional
  add-ons for `pt-reviewer` / `pt-security`).
- Not installed: Chrome DevTools MCP (sends usage data to Google by default),
  gstack, Ruflo.

## Decided by Jayveer

- Approach A (own team on Superpowers, standard subagents).
- Quality over cost: more checks and loops are fine.
- No skills installed until the design is approved.
- Browsers: Obscura for quick looks, Playwright (WebKit/Chromium/Firefox) for
  tests and verdicts (2026-12-12).
- Existing sites: full checklist for changed parts only; the rest reported;
  no look/theme changes without his OK (2026-12-12).

## Calls made by Claude (Jayveer to check)

- **Benchmark runs** happen in a throwaway folder (`~/product-team/bench/`),
  never on client code. All contenders get the same two gates, auto-approved by
  a fixed script for benchmark runs only, with the same narrow permission
  allowlist (no bypass mode). Real projects always use Jayveer's gates.
- **Hidden tests** are written by a separate Claude session that never sees the
  agent files, and frozen (checksum) before any contender runs.
- **Improvement cap**: at most 3 improve-and-re-run rounds. If we still don't win
  everywhere, stop and report honestly where we lose and why.
- **Missing tooling** (plain HTML/JS projects with no lint/tests): the team adds
  lightweight lint + Playwright; the finish check runs whatever exists.
- **Preview deploy** where the host has no previews (e.g. some Render plans): preview
  = production build served locally (or a branch deploy where the host supports
  it); production deploy = merge to main, only after Jayveer's OK.
- **GitHub repo settings** (required CI check, branch protection): the team
  prepares the workflow file and asks Jayveer per repo before changing settings.

## Left to the builder

- Exact prompt wording of each agent, hook scripts, state-file schema.
- How deploy target is detected (Render / Vercel / GitHub Pages / none).
- Which benchmark tasks exactly, within the three shapes above.

## Addendum 2026-12-14: Design team (Jayveer's request)

Jayveer asked for a design team that fully owns UI and UX at an elite level. It must be fluent in the laws of design and as creative as possible, and must not produce a template look. He chose to add it before the benchmark, so all of our team's runs use it, and to add a blind design score for every contender.

Two new agents:

- **pt-designer** runs after the planner and before the tests.
  - It writes `.product-team/design.md`, which is shown at Gate 1 with the spec, and can add design acceptance criteria to the spec for QA to test.
  - The direction is specific to the client (brand mood, audience) and is never a default template.
  - It covers:
    - type scale and font pairing, using system or self-hosted fonts only (no third-party font CDN, for APP 8 and performance);
    - colour tokens, with every text/background pair at WCAG AA or better and the ratios listed;
    - an 8-pt spacing grid;
    - layout per breakpoint (375/768/1440);
    - components and their states: hover, focus, active, disabled, loading, empty and error;
    - motion, with prefers-reduced-motion respected;
    - imagery and iconography;
    - the main user journeys;
    - UX copy rules.
  - It names the design laws each key choice rests on: Hick, Fitts, Jakob, Miller, Tesler, Gestalt proximity, similarity and common region, visual hierarchy, aesthetic-usability, Doherty threshold and Von Restorff.
  - It produces tokens as CSS custom properties, so the builder applies them exactly.
  - It uses the installed skills where useful: frontend-design, web-design-guidelines and design:ux-copy.
  - **Existing sites:** it extracts the existing look into tokens and designs only the new or changed parts in that style. Any change to the existing look is a proposal that needs Jayveer's OK, and it never restyles wholesale.
- **pt-design-reviewer** runs after each build phase, in parallel with pt-reviewer. It is read-only.
  - It takes Playwright screenshots, WebKit first, then Chromium and Firefox, at 375/768/1440, plus interaction states.
  - It checks them against design.md: hierarchy, alignment to the grid, spacing rhythm, type, contrast, tap targets of at least 44px, focus visibility, states, overflow, consistency and polish.
  - Every finding cites a screenshot path and the CSS selector or file:line. Findings go to the builder through the lead, in the same fix loop and with the same 5-round cap.
  - It approves only when the build matches the design direction at all 3 widths.

Lead flow change: planner → designer → Gate 1 (spec + design) → tests → build/review (code review + design review) → … The order of the other stages does not change.

The blind design score is a benchmark addition. For each contender result, score.sh takes the same set of screenshots: key pages at 375 and 1440, plus the form error state. A fresh `claude -p` judge (Superpowers off, no repo access) scores them without knowing which team made them, against a fixed 10-item rubric (0–10 each, total out of 100). The rubric is fixed before any scoring and is stored in `bench/design-rubric.md`. It is reported as an extra column, `design_score`.
