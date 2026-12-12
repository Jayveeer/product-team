# Product Team Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `/product-team` skill plus seven `pt-*` subagents and guard hooks that take any website/web app from brief to verified, production-ready release, and a benchmark that proves it beats the alternatives.

**Architecture:** Source lives in the git repo `~/product-team/`; `scripts/install.sh` symlinks agents into `~/.claude/agents/` and the skill into `~/.claude/skills/product-team/`. The main session runs the skill as lead; roles are user-level subagents whose limits come from `tools`/`disallowedTools` and frontmatter `hooks` (not `permissionMode`, which is ignored when the main session is in auto/acceptEdits). Per-project state lives in `<project>/.product-team/`.

**Tech Stack:** Bash (hooks, scripts, tests — no test framework dependency), `jq`, Markdown subagents/skills, Playwright (`@playwright/test`, WebKit/Chromium/Firefox), `@axe-core/playwright`, Lighthouse CLI, Obscura (`~/.local/bin/obscura`) for quick looks.

**Spec:** `~/product-team/docs/2026-12-12-product-team-design.md`

## Global Constraints

- All agent names prefixed `pt-`; skill name `product-team`. Must not clash with installed `develop-team`, `review-team`, `ship`.
- Never use or recommend `--dangerously-skip-permissions` / bypass mode.
- No code or client data to third-party AI or telemetry: no Chrome DevTools MCP, gstack, Ruflo; Lighthouse always run with `--no-enable-error-reporting`.
- Production deploy only by the lead after the user's explicit OK (AskUserQuestion). No `pt-*` agent may run a production deploy command.
- Builder may not edit `tests/e2e/**`, `.product-team/spec.md`, `.github/workflows/**`, `playwright.config.*`.
- Reviewer, security, QA: no Edit/Write on app source. QA may write only `tests/e2e/**` and `playwright.config.*`.
- Review loop: stop after 5 rounds without clean result and report to the user.
- Existing sites: full Production-Ready Definition for changed parts; rest reported; no look/theme changes without the user's OK.
- Browsers: Obscura for quick looks (confirm odd renders in WebKit); Playwright WebKit+Chromium+Firefox for tests and verdicts.
- GitHub repo settings changes (branch protection, required checks) only after asking the user per repo.
- Benchmark only in `~/product-team/bench/`, never on client code; max 3 improve-and-re-run rounds.

## Review Focus

1. Plain HTML/JS project with no `package.json` → `require-green.sh` must still pass/fail sensibly (run only checks that exist; Playwright via `npx` against a static server), not error out. Test in Task 3.
2. Project paths containing spaces (e.g. `~/Client Sites/Foo`) → every hook and script quotes paths. Tests in Tasks 2–4 use a temp dir with a space.
3. Stop hook that keeps failing → must not loop forever: block at most 5 consecutive times, then allow stop and record `"green": false` in state. Test in Task 3.
4. Builder writing protected files via Bash (`sed -i`, `>`, `rm`, `mv`, `tee`, `cp`) instead of Edit → blocked by hook, and integrity check catches anything that slips past. Tests in Tasks 2 and 5.
5. Existing repo with uncommitted changes or sitting on `main` → lead refuses to start until changes are committed/stashed by the user, and always works on a `pt/<slug>` branch. Test in Task 7 (smoke run).

---

## File map

```
~/product-team/
  agents/pt-planner.md pt-builder.md pt-reviewer.md pt-refiner.md
         pt-security.md pt-qa.md pt-release.md
  skills/product-team/SKILL.md
  skills/product-team/references/production-ready.md   # the 13-item definition
  skills/product-team/references/state.md              # state.json schema + report template
  hooks/protect-paths.sh      # PreToolUse: blocks writes to protected paths
  hooks/require-green.sh      # Stop/SubagentStop: lint+types+tests must pass
  hooks/guard-deploy.sh       # PreToolUse(Bash): blocks production deploy commands
  scripts/install.sh uninstall.sh
  scripts/pt-integrity.sh     # snapshot|verify checksums of protected files
  scripts/lint-agents.sh      # validates agent frontmatter + tool limits
  tests/run.sh tests/lib.sh tests/test_*.sh tests/fixtures/
  bench/tasks/{a-booking,b-dashboard,c-fix-extend}/  bench/judge/ (sealed)
  bench/run.sh bench/score.sh bench/results/
```

---

### Task 1: Repo, test runner, install/uninstall

**Files:**
- Create: `scripts/install.sh`, `scripts/uninstall.sh`, `tests/run.sh`, `tests/lib.sh`, `tests/test_install.sh`, `.gitignore` (`bench/results/`, `node_modules/`)

**Interfaces:**
- Produces: `tests/lib.sh` with `assert_eq <expected> <actual> <msg>`, `assert_exit <code> <cmd...>`, `mktmp_space` (makes a temp dir whose path contains a space, echoes it). `tests/run.sh` runs every `tests/test_*.sh`, prints PASS/FAIL per test, exits non-zero on any failure.
- Produces: `install.sh` honours `$HOME` (so tests can use a fake HOME); symlinks `agents/*.md` → `$HOME/.claude/agents/`, `skills/product-team` → `$HOME/.claude/skills/product-team`; refuses (exit 1, message) if a non-symlink file of the same name exists. `uninstall.sh` removes only symlinks that point into the repo.

- [ ] **Step 1:** `git init` in `~/product-team` (repo already holds `docs/`); commit the docs.
- [ ] **Step 2: Write failing tests** `test_install.sh`: with `HOME=$(mktmp_space)`: (a) after install, `readlink "$HOME/.claude/agents/pt-planner.md"` equals repo path; (b) a pre-existing regular file `pt-planner.md` makes install exit 1 and stay untouched; (c) uninstall removes our links but leaves an unrelated `$HOME/.claude/agents/other.md`. Use a stub `agents/pt-planner.md` created in the test.
- [ ] **Step 3:** Run `bash tests/run.sh` → FAIL (scripts missing).
- [ ] **Step 4:** Implement `install.sh`, `uninstall.sh`, `lib.sh`, `run.sh`.
- [ ] **Step 5:** Run `bash tests/run.sh` → all PASS.
- [ ] **Step 6:** Commit `"scaffold repo, test runner, install scripts"`.

### Task 2: protect-paths hook

**Files:**
- Create: `hooks/protect-paths.sh`, `tests/test_protect_paths.sh`, `tests/fixtures/hook-input/*.json`

**Interfaces:**
- Produces: `hooks/protect-paths.sh` — reads PreToolUse JSON on stdin (`tool_name`, `tool_input.file_path` / `tool_input.command`, `cwd`). Env `PT_PROTECT` = colon-separated glob list (default: `tests/e2e/**:.product-team/spec.md:.github/workflows/**:playwright.config.*`). Exit 2 + stderr `"pt: <path> is protected for this role"` when blocked; exit 0 otherwise.
- Blocks: `Edit`, `Write`, `MultiEdit`, `NotebookEdit` whose path (resolved relative to `cwd`) matches; `Bash` whose command contains a protected path together with a write form (`>`, `>>`, `sed -i`, `rm`, `mv`, `cp … <protected>`, `tee`, `truncate`, `git checkout --`, `git restore`).
- Allows: reads (`cat tests/e2e/x.spec.ts`, `npx playwright test`).

- [ ] **Step 1: Failing tests:** blocked → `Edit tests/e2e/home.spec.ts`, `Write .product-team/spec.md`, `Bash "sed -i '' s/a/b/ tests/e2e/a.spec.ts"`, `Bash "echo x > tests/e2e/a.spec.ts"`, `Bash "rm -rf tests/e2e"`, absolute path inside a cwd containing a space. Allowed → `Edit src/app.js`, `Bash "npx playwright test"`, `Bash "cat tests/e2e/a.spec.ts"`. Assert exit codes 2/0 and stderr text.
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implement with `jq`; normalise paths with `cd "$cwd"` + prefix strip; glob match via bash `[[ $p == $glob ]]` with `extglob`/`globstar`.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `"add protect-paths hook"`.

### Task 3: require-green hook

**Files:**
- Create: `hooks/require-green.sh`, `tests/test_require_green.sh`, `tests/fixtures/proj-node-pass/`, `proj-node-fail/`, `proj-static/` (plain `index.html`, no package.json)

**Interfaces:**
- Produces: `hooks/require-green.sh` — Stop/SubagentStop hook. In `cwd`: if `.product-team/checks.sh` exists run it; else run, when present, `npm run -s lint`, `npm run -s typecheck` (or `npx tsc --noEmit` if `tsconfig.json`), `npm test -s` (skip `npm test` if the script is npm's default "no test specified"). Static project with no package.json: only checks that exist (none → pass). Fail → exit 2 with the last 40 lines of failing output on stderr, increment `.product-team/.green-attempts`. Pass → reset counter, exit 0. After 5 consecutive blocks → exit 0 and set `"green": false` in `.product-team/state.json` (jq; create if missing).
- E2E tests are **not** run here (they are expected to fail mid-build); QA runs them.

- [ ] **Step 1: Failing tests:** pass fixture → exit 0; fail fixture → exit 2 and stderr contains the failing test name; static fixture → exit 0; fail fixture 6 times → sixth exit 0 and `jq .green state.json` = `false`; fixture path contains a space.
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `"add require-green hook"`.

### Task 4: guard-deploy hook

**Files:**
- Create: `hooks/guard-deploy.sh`, `tests/test_guard_deploy.sh`

**Interfaces:**
- Produces: `hooks/guard-deploy.sh` — PreToolUse(Bash). Exit 2 with `"pt: production deploy is done by the lead after the user's OK"` for: `vercel --prod`/`vercel deploy --prod`, `netlify deploy --prod`, `git push` to `main`/`master` (explicit refspec, or bare `git push` while on main/master — check `git -C "$cwd" branch --show-current`), `gh pr merge`, `render deploy`/Render deploy-hook URLs (`api.render.com/deploy`), `firebase deploy`, `wrangler deploy` without `--env preview`. Allows preview forms (`vercel` without `--prod`, `git push origin pt/…`).

- [ ] **Step 1: Failing tests** for each blocked form and three allowed forms (`vercel`, `git push -u origin pt/booking`, `npm run build`); bare `git push` inside a fixture repo on `main` → blocked, on `pt/x` → allowed.
- [ ] **Step 2:** Run → FAIL. **Step 3:** Implement. **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `"add guard-deploy hook"`.

### Task 5: Integrity check, Production-Ready Definition, state schema

**Files:**
- Create: `scripts/pt-integrity.sh`, `tests/test_integrity.sh`, `skills/product-team/references/production-ready.md`, `skills/product-team/references/state.md`

**Interfaces:**
- Produces: `pt-integrity.sh snapshot <project>` writes `.product-team/integrity.sha256` (shasum -a 256 of every protected file, sorted); `pt-integrity.sh verify <project>` exit 0 if unchanged, exit 1 listing changed/added/removed files.
- Produces: `production-ready.md` — the spec's 13 items verbatim, each with: how it's checked (exact command), which agent checks it, and the "not applicable" rule (must be declared in spec with reason).
  - Item 7 thresholds exactly: Performance ≥ 90, Accessibility ≥ 95, Best Practices ≥ 95, SEO ≥ 90 (Lighthouse mobile, `--no-enable-error-reporting`).
  - Item 5 widths: 375, 768, 1440; engines WebKit, Chromium, Firefox.
- Produces: `state.md` — schema of `.product-team/state.json`: `{slug, branch, stage, round, gates:{spec:{approved,at}, preview:{approved,at,url}}, green, prd:{"1":"pass|fail|na",…"13":…}, findings:[{id,agent,severity,file,line,status}], cost_notes}` and the final report template (`.product-team/report.md`).

- [ ] **Step 1: Failing tests:** snapshot then verify → 0; edit a protected file → verify 1 naming it; add a new file under `tests/e2e/` → verify 1; path with space.
- [ ] **Step 2:** Run → FAIL. **Step 3:** Implement script; write both reference docs. **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `"add integrity check and production-ready definition"`.

### Task 6: The seven agents + agent linter

**Files:**
- Create: `agents/pt-*.md` (7), `scripts/lint-agents.sh`, `tests/test_lint_agents.sh`

**Interfaces:**
- Consumes: hooks from Tasks 2–4 (referenced by absolute path `~/product-team/hooks/…` in frontmatter `hooks`), `production-ready.md`, `state.md`.
- Produces, per agent (frontmatter → body essentials):

| Agent | model | tools / disallowedTools | hooks | Body must state |
|---|---|---|---|---|
| pt-planner | opus | Read, Grep, Glob, WebSearch, Write (only `.product-team/spec.md`) | protect-paths with `PT_ALLOW_ONLY=.product-team/spec.md`; guard-deploy | spec format: pages, features, numbered testable acceptance criteria (AC-1…), privacy/compliance notes (AU checks when client is Australian), deploy target, PRD items marked n/a with reason, existing-site scope rule |
| pt-builder | opus, `isolation` not used (lead manages branch) | all except WebFetch | protect-paths (default list), guard-deploy, require-green (Stop) | Superpowers TDD; one phase at a time; never weaken tests; reply to reviewer findings via SendMessage; no theme/look changes outside spec |
| pt-reviewer | opus | Read, Grep, Glob, Bash (read-only commands), SendMessage; disallowed Edit, Write, MultiEdit, NotebookEdit | guard-deploy | every finding: severity, file:line, evidence or repro; drop unproven; checks spec conformance + redundancy hints |
| pt-refiner | sonnet | all except WebFetch | protect-paths, guard-deploy, require-green | behaviour-preserving only; remove duplication/dead code; no visual changes |
| pt-security | opus | Read, Grep, Glob, Bash; disallowed Edit/Write/MultiEdit | guard-deploy | secrets scan, `npm audit --audit-level=high`, input validation, auth, headers, AU privacy flags |
| pt-qa | opus | Bash, Read (only `tests/e2e/**`, spec), Write/Edit (only `tests/e2e/**`, `playwright.config.*`), Obscura MCP tools | protect-paths with `PT_ALLOW_ONLY=tests/e2e/**:playwright.config.*` and `PT_DENY_READ=src/**:app/**:lib/**:components/**:pages/**:*.js:*.ts:*.css` (except `tests/e2e/**`, config files); guard-deploy | two modes: `write-tests` (from AC list, before build, every AC → ≥1 test) and `verify` (full PRD pass: Playwright 3 engines × 3 widths, axe, Lighthouse, console/network errors, links, 404, states, forms); Obscura for quick looks, WebKit to confirm odd renders; installs `@playwright/test @axe-core/playwright lighthouse` as devDependencies if missing; must not read app source |
| pt-release | sonnet | Bash, Read | guard-deploy | detect host (vercel.json / render.yaml / netlify.toml / none); preview deploy or local prod build served on a port; smoke suite on preview URL; never production |

- protect-paths gets two more modes: `PT_ALLOW_ONLY` (colon-separated globs) → block any write outside them; `PT_DENY_READ` → also match `Read`, `Grep`, `Glob` (path/pattern) and `Bash` read forms (`cat`, `head`, `less`, `grep -r`) on those globs, so QA judges the product only through the browser. Add tests for both in `test_protect_paths.sh` (extend Task 2's file) before implementing.
- `lint-agents.sh agents/` checks: each file has `name` (= filename, `pt-` prefix) and `description`; reviewer/security/release have no Edit/Write/MultiEdit available; builder/refiner have require-green; every agent has guard-deploy; referenced hook paths exist. Exit 1 listing violations.

- [ ] **Step 1: Failing tests:** `test_lint_agents.sh` on fixture agents: a reviewer with `Edit` allowed → violation; builder without require-green → violation; the real `agents/` → exit 0. Mode tests in `test_protect_paths.sh`: `PT_ALLOW_ONLY=tests/e2e/**` blocks `Write src/a.js`, allows `Write tests/e2e/a.spec.ts`; `PT_DENY_READ=src/**` blocks `Read src/app.js` and `Bash "cat src/app.js"`, allows `Read tests/e2e/a.spec.ts`.
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implement both modes, linter, and write the 7 agent files.
- [ ] **Step 4:** Run `bash tests/run.sh` → PASS.
- [ ] **Step 5:** Commit `"add pt agents and agent linter"`.

### Task 7: The `/product-team` lead skill + end-to-end smoke run

**Files:**
- Create: `skills/product-team/SKILL.md`, `tests/fixtures/smoke-brief.md` (one-page static "café hours + contact form" site)
- Modify: none

**Interfaces:**
- Consumes: all agents, `pt-integrity.sh`, references.
- Produces: `SKILL.md` flow, exactly per the spec's Flow section:
  1. Preflight: git repo? (init if new project; if existing and dirty or on main → stop and ask user to commit/stash; then create `pt/<slug>` branch). Warn and stop if session permission mode is bypass. Create `.product-team/`.
  2. pt-planner → spec → **Gate 1** AskUserQuestion (approve / change).
  3. pt-qa `write-tests` → `pt-integrity.sh snapshot`.
  4. Per phase: pt-builder → `pt-integrity.sh verify` (fail → revert protected files from git, warn) → pt-reviewer; Critical/Important → builder (SendMessage), max 5 rounds then stop and report.
  5. pt-refiner → tests green. 6. pt-security → fixes → re-check.
  7. pt-qa `verify` → failures to builder → loop (shares the 5-round cap per finding class).
  8. pt-release preview → **Gate 2** AskUserQuestion with preview URL + PRD table → lead runs production deploy itself → pt-release post-deploy smoke on live URL.
  9. Write `.product-team/report.md`; GitHub required-check setup offered, only on the user's yes.
- Update `state.json` at every stage (resume: if state exists, continue from `stage`).

- [ ] **Step 1:** Write `SKILL.md`; run `bash scripts/install.sh`; `bash scripts/lint-agents.sh agents/` → exit 0.
- [ ] **Step 2: Smoke run** in `/private/tmp/…/scratchpad/pt-smoke Site/` (space in path) with `smoke-brief.md`, deploy target "none". Expected: spec with AC list; e2e tests written before code and initially failing; final `state.json` has every PRD item pass or n/a; `report.md` exists; `pt-integrity.sh verify` exit 0.
- [ ] **Step 3:** Smoke run on a copy of a dirty repo on `main` → lead stops with the commit/stash message (Review Focus 5).
- [ ] **Step 4:** Fix anything the smoke runs exposed; re-run until both expectations hold.
- [ ] **Step 5:** Commit `"add product-team lead skill"`.

### Task 8: Benchmark — tasks and sealed judge

**Files:**
- Create: `bench/tasks/a-booking/brief.md`, `bench/tasks/b-dashboard/brief.md` + `data.json`, `bench/tasks/c-fix-extend/` (small buggy site with exactly 10 planted bugs, list kept only in judge), `bench/judge/**`, `bench/judge.sha256`

**Interfaces:**
- Produces: for each task, `bench/judge/<task>/hidden.spec.ts` (Playwright, run against `BASE_URL`), `bench/judge/<task>/checklist.md` (PRD items applicable), `bench/judge/c-fix-extend/planted-bugs.md`.
- **Judge is written by a fresh subagent told never to read `agents/` or `skills/`**, given only the briefs and `production-ready.md`. Lead then writes `bench/judge.sha256` and commits it before any contender runs.

- [ ] **Step 1:** Write the three briefs (plain client-style language; same text for every contender).
- [ ] **Step 2:** Dispatch the sealed-judge subagent; it writes `bench/judge/**`.
- [ ] **Step 3:** Check hidden tests run (`npx playwright test --list` per task) and fail against an empty site.
- [ ] **Step 4:** `shasum -a 256` all judge files → `bench/judge.sha256`; commit `"seal benchmark judge"`.

### Task 9: Contenders, runs, scoring, report

**Files:**
- Create: `bench/run.sh`, `bench/score.sh`, `bench/contenders.md`, `bench/results/<date>/…`, `docs/benchmark-results.md`

**Interfaces:**
- Produces: `bench/run.sh <contender> <task>` copies the task into `bench/results/<date>/<contender>/<task>/`, runs `claude -p` with the contender's entry prompt and the shared narrow allowlist (`--allowedTools` list in `bench/contenders.md`; no bypass), gates auto-approved by a fixed reply in the prompt for all contenders equally, records tokens/time from `--output-format json`.
- Produces: `bench/score.sh <results-dir>` verifies `judge.sha256` first (abort if changed), serves each result, runs hidden tests (3 engines), checklist items, planted-bug count for task c, then a fresh-reviewer bug count; writes `scores.csv` (`contender,task,hidden_pass,hidden_total,planted_found,prd_met,escaped_bugs,tokens,minutes`).
- Contenders: `product-team`, `superpowers-only`, `community-pack` (pick dream-team or ai-crew after reading its whole repo in `bench/contenders/<name>/`; rejected if it runs unread scripts, needs bypass, or phones home), `plain-claude`.
- Note: `claude -p` cannot answer AskUserQuestion; `SKILL.md` gets an env switch `PT_BENCH_AUTO_APPROVE=1` that treats both gates as approved and is refused unless cwd is inside `~/product-team/bench/results/`. Add a test for that refusal to `tests/` before implementing.

- [ ] **Step 1:** Write the auto-approve refusal test → FAIL → implement in SKILL.md preflight helper script `scripts/pt-bench-guard.sh` → PASS. Commit.
- [ ] **Step 2:** Read the community pack fully; record verdict in `contenders.md`.
- [ ] **Step 3:** Implement `run.sh`, `score.sh`; dry-run `score.sh` on the empty-site results → all zeros, sha check passes.
- [ ] **Step 4:** Run 4 contenders × 3 tasks. Run `score.sh`.
- [ ] **Step 5:** Win condition: product-team highest on `hidden_pass` and lowest on `escaped_bugs` in all 3 tasks. If not: study losses, change agents, re-run (max 3 rounds total; judge stays sealed).
- [ ] **Step 6:** Write `docs/benchmark-results.md` (table, losses, cost per run, honest verdict). Commit.
