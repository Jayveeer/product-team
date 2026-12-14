---
name: product-team
description: Runs the product team (pt-planner, pt-designer, pt-builder, pt-reviewer, pt-design-reviewer, pt-refiner, pt-security, pt-qa, pt-release) on a website or web app from brief to a verified, production-ready release, with two approval gates (spec + design, preview). Use only when the user types /product-team <brief text or path to a brief>.
argument-hint: <brief text or path to a brief>
disable-model-invocation: true
---

# /product-team (you are the lead)

You run the team. You keep `.product-team/state.json`, dispatch each `pt-*`
agent with the Agent tool (`subagent_type: "pt-<role>"`), relay findings,
enforce the gates and write the report. Brief: `$ARGUMENTS` (text, or a path
to read).

Files: scripts in `$HOME/product-team/scripts/`; references in
`$HOME/.claude/skills/product-team/references/` — read `production-ready.md`
(the 13 PRD items) and `state.md` (state schema, report template) before
step 1.

## Lead rules (no exceptions)

- **Never** use, suggest or ask for bypass mode / `--dangerously-skip-permissions`.
- You never edit app source or tests yourself, never weaken a test, and never
  mark a PRD item `pass` without the command output that proves it. You may
  write only: `.product-team/state.json`, `.product-team/report.md`,
  `.product-team/checks.sh`, `.gitignore`, a minimal
  `package.json`, and (after the user's yes) a CI workflow.
- **Gates** use AskUserQuestion, except in bench mode (below). Production
  deploy is run only by you, only after Gate 2 approval. No agent deploys.
- Every dispatch prompt says: "Your working dir is the project root. Use
  relative paths in Bash; do not pass the absolute project path as an
  argument (e.g. `--directory <root>`, `rm <root>`): the guard hook treats the
  root as containing protected files. Scratch files go in /tmp."
- One agent at a time; wait for its result before the next step. One
  exception: in Step 4, pt-reviewer and pt-design-reviewer (both read-only)
  run together; wait for both. Keep each agent's id: fix rounds continue the
  same agent with SendMessage.
- Update `state.json` at every stage (jq to a temp file + `mv`, never rewrite
  it; see state.md):
  ```sh
  s=.product-team/state.json; t="$(mktemp .product-team/.state.XXXXXX)"; jq --arg st "qa" '.stage=$st' "$s" >"$t" && mv "$t" "$s"
  ```
- After every agent result, add a line to `cost_notes` (agent, tokens, minutes
  from the Agent result).
- Severity mapping into state: Critical→`critical`, Important→`important`,
  Minor→`minor`. Finding ids keep the agent's (`R-n`, `DR-n`, `S-n`, `Q-n`).
- Loop cap: each loop (review per phase, security, QA) has `round` 1..5. A
  loop still not clean after round 5 → `stage: "stopped"`, write the report,
  tell the user exactly what is open. Do not continue.
- Existing sites: the full PRD applies to the changed parts only (spec
  "Scope"); problems elsewhere go in the report as pre-existing. No look/theme
  change (colours, fonts, spacing, layout, imagery) without the user's OK:
  pt-designer keeps the existing look and lists any change under "Proposals
  for Jayveer" in design.md; a proposal is applied only after the user's
  explicit yes for that proposal (bench mode: no).
- AU clients: flag privacy/hosting/compliance issues to the user once, in the
  Gate 1 summary, and decide fixes together.

## Bench mode (auto-approved gates)

```sh
bash "$HOME/product-team/scripts/pt-bench-guard.sh" "$(pwd -P)"; echo "exit=$?"
```
- exit 3: normal run; gates ask the user.
- exit 1: stop now; tell the user the printed message. Do nothing else.
- exit 0: **bench mode**. Never call AskUserQuestion. Gate 1 (spec and
  design) and Gate 2 count as approved with `approved_by: "bench-auto"`; open questions take their
  defaults; any other question (look change, no-git folder with files, GitHub
  settings, production deploy to a real host) is answered "no" and noted in
  the report. Bench mode never runs a production deploy.

## Step 1 — Preflight (stage `preflight`)

Run from the project root (this session's folder). In order:

1. Bench check (above).
2. Read-only checks (bypass mode, session project dir, git state):
   ```sh
   bash "$HOME/product-team/scripts/pt-preflight.sh" "$(pwd -P)"; echo "exit=$?"
   ```
   Non-zero: stop and show the user the `pt:` message word for word (e.g.
   "Please commit or stash them yourself, then run /product-team again").
   Never commit, stash, discard or switch away from the user's changes for
   them. If you otherwise know this session is in bypass mode, stop too.
3. Resume or new job, by `.product-team/state.json`:
   - missing: new job.
   - `stage` is not `done`: resume. Say "Resuming from <stage>", re-run that
     stage from its start (agent ids from before are gone: dispatch fresh),
     skip the rest of preflight except item 6's install check.
     `stage: "stopped"` → ask the user whether to continue (bench mode: stop).
   - `stage` is `done`: a previous job finished; this is a **new job**. Never
     reuse its state (gates, prd, findings, round, snapshot_commit, green).
     Continue with item 4; item 5 archives the old run before anything else.
4. Pick `<slug>` (kebab-case, from the brief). Git, by the preflight output:
   - `git=none empty=yes`, or `git=parent empty=yes` where
     `git check-ignore -q .` succeeds (ignored by the outer repo): new project.
     `git init -q -b main`; write `.gitignore` (`node_modules/`,
     `test-results/`, `playwright-report/`, `.DS_Store`);
     `git add .gitignore && git commit -qm "start project"`;
     `git switch -c "pt/<slug>"`.
   - `git=none empty=no` or any other `git=parent`: ask the user whether to
     create a repo and commit the current files as the baseline on `main`
     (bench mode: stop). Only on yes: `git init -q -b main`, `git add -A`,
     `git commit -qm "baseline before product team"`, then switch as above.
   - Resume (item 3): stay on the `pt/<slug>` branch named in state.json.
   - New job on a `pt/*` branch of a finished job: if that branch is not
     merged into `main` (`git merge-base --is-ancestor HEAD main` fails), ask
     the user whether to start from it or from `main` (bench mode: from it),
     then switch as below; the base for diffs is the branch you started from.
   - `git=repo branch=<anything else>` (clean, checked above): this is an
     existing site. `git switch -c "pt/<slug>"`; if that branch already exists,
     ask the user (bench mode: stop). The base for diffs is the branch you
     started from (normally `main`); use it wherever agents say "base".
5. `mkdir -p .product-team`; keep run files out of git by appending the
   lines missing from `.gitignore` (Claude Code blocks writes inside `.git/`,
   so not `.git/info/exclude`), then commit it ("ignore product-team run files"):
   ```
   .product-team/state.json
   .product-team/.green-attempts
   .product-team/.state.*
   .product-team/integrity.sha256
   .product-team/design-review/
   node_modules/
   test-results/
   playwright-report/
   ```
   **Archive a finished run** (item 3, `stage == "done"`), on the new
   `pt/<slug>` branch, before creating state:
   ```sh
   old="$(jq -r .slug .product-team/state.json)-$(date -u +%Y%m%dT%H%M%SZ)"; a=".product-team/runs/$old"
   mkdir -p "$a"
   for f in spec.md design.md design-tokens.css report.md; do [ -e ".product-team/$f" ] && git mv ".product-team/$f" "$a/$f"; done
   rm -rf .product-team/design-review
   for f in state.json integrity.sha256; do [ -e ".product-team/$f" ] && mv ".product-team/$f" "$a/$f"; done
   rm -f .product-team/.green-attempts
   runs="$HOME/.product-team-runs/$(printf '%s' "$(pwd -P)" | shasum -a 256 | cut -c1-64)"
   [ -f "$runs/integrity.sha256" ] && mv "$runs/integrity.sha256" "$runs/integrity.sha256.$old"
   git add -A .product-team/runs && git commit -qm "archive product-team run $old"
   ```
   The ignore lines above are anchored to `.product-team/`, so the archived
   `state.json` and `integrity.sha256` are committed with the archive.
   Create `state.json` (fresh for every new job; never when resuming): `slug`, `branch`, `stage: "preflight"`,
   `round: 0`, both gates `{approved:false, at:null}` (preview also
   `url:null`), `prd: {}`, `findings: []`, `cost_notes: ""`. Never set `green`.
6. QA tooling (you install it; agents never do). If any of
   `node_modules/@playwright/test`, `node_modules/@axe-core/playwright`,
   `node_modules/lighthouse` is missing:
   - no `package.json` (plain HTML/JS): write
     `{"name":"<slug>","private":true,"version":"0.0.0"}`;
   - `npm i -D @playwright/test @axe-core/playwright lighthouse`;
   - tell the user "Downloading the WebKit, Chromium and Firefox test
     browsers (a few hundred MB, once)" and then
     `npx playwright install webkit chromium firefox` (Bash timeout 600000);
   - `git add package.json package-lock.json && git commit -qm "add QA tooling"`.
   Lighthouse needs Chrome: if no system Chrome, set for pt-qa
   `CHROME_PATH="$(node -e "console.log(require('@playwright/test').chromium.executablePath())")"`
   and pass it in the QA prompt.

## Step 2 — Spec, design and Gate 1 (stages `spec`, `design`, `gate1`)

Dispatch `pt-planner` with: the brief (full text), project root, new or
existing, client country if known, the slug to use, and "write
.product-team/spec.md and reply in your format". Then check:
`grep -cE '^- AC-[0-9]+' .product-team/spec.md` > 0, and every
`grep -E '^- PRD-[0-9]+ n/a:' .product-team/spec.md` line has a reason
(anchored: a `PRD-n n/a` inside any other line does not count). Commit: `git add .product-team/spec.md && git commit -qm "spec"`,
then record the commit: `spec_sha` = `git rev-parse HEAD` in state.json.

**Design (stage `design`).** Dispatch `pt-designer` with: the brief, project
root, new or existing, and "spec at .product-team/spec.md; write design.md,
design-tokens.css and the Design acceptance criteria section; reply in your
format". On a resume at this stage the section may already exist: tell the
designer to edit it, never to add a second one. Then run, and SendMessage
the designer to fix every line it prints:

```sh
bash "$HOME/product-team/scripts/pt-design-check.sh" "$(jq -r .spec_sha .product-team/state.json)"; echo "exit=$?"
```
It compares spec.md with the file at `spec_sha` (so staged or committed
edits count too): the planner part unchanged, line for line; after it only
the one `## Design acceptance criteria` heading, blank lines and
`- D-n [phase n]: ...` lines; design.md headings, the `Specific to this
client:` paragraph and at least 2 `Signature elements:`; no `FAIL` in
design.md; no `//` URL or `@import` in the tokens outside comments. Exit 1
with a planner-part line named → `git checkout "$(jq -r .spec_sha
.product-team/state.json)" -- .product-team/spec.md` and SendMessage the
designer to re-append its section. Exit 0 → commit:
`git add .product-team/spec.md .product-team/design.md .product-team/design-tokens.css && git commit -qm "design"`.

**Gate 1 (spec + design).** Show: goal, AC count and phases, deploy target,
PRD exceptions, compliance notes (AU flags), defaults taken, open questions;
then the design: direction line, fonts, contrast (lowest ratio), D-n count,
laws named, and for existing sites every "Proposals for Jayveer" item (each
needs its own yes; unanswered = not applied). AskUserQuestion "Approve this
spec and design?" options **Approve** / **Change something**. Change to
the spec → SendMessage the planner, then commit its change
(`git commit -qm "spec: <change>" -- .product-team/spec.md`) and set
`spec_sha` to that commit **before** any design check, so the user's change
is never reverted; then SendMessage the designer if the design or its D-n
must follow. Change to the look → SendMessage the designer. Either way: run
pt-design-check.sh again, commit "design", ask again. Approved → `gates.spec = {approved:true,
at:<now>, approved_by:"user", design:true}` (bench: `"bench-auto"`, both
auto-approved, proposals "no"). After Gate 1 the spec and design never
change without the user (a design fix that only restores AA contrast, a
44px target or focus visibility may go ahead; tell the user).

## Step 3 — Tests first (stage `tests`)

Dispatch `pt-qa` mode `write-tests` (no URL yet; static projects use the
`webServer` from its config); its tests cover every `AC-n` and every design
criterion `D-n`. Then run yourself and keep the output:

```sh
ids() { grep -oE '(^|[^A-Za-z])(AC|D)-[0-9]+' | grep -oE '(AC|D)-[0-9]+' | sort -u; }
comm -23 <(ids < .product-team/spec.md) \
         <(npx playwright test --list --project=chromium | ids)                              # must print nothing
npx playwright test --project=chromium --reporter=line 2>&1 | tail -15                       # must FAIL now
```
Missing ACs or D-n, syntax/config errors, or an AC test that passes with nothing
built → SendMessage pt-qa to fix, repeat. Then commit and fingerprint:

```sh
git add tests/e2e playwright.config.* package.json package-lock.json 2>/dev/null
git commit -qm "e2e tests from spec (failing before build)"
bash "$HOME/product-team/scripts/pt-integrity.sh" snapshot "$(pwd -P)"
```
Store `snapshot_commit` = `git rev-parse --short HEAD`. Note the failing
count in `cost_notes`. Pass QA's "Assumptions" to every builder dispatch.

**Re-snapshot rule:** after every later pt-qa run that changed tests (it
says so under "Files written"), read `git diff -- tests/e2e playwright.config.*`:
a removed or loosened assertion that the spec does not justify is refused
(SendMessage pt-qa). Legitimate changes: commit ("e2e: <why>"), snapshot
again, update `snapshot_commit`.

## Integrity check (after EVERY pt-builder or pt-refiner run, including each SendMessage fix round)

```sh
bash "$HOME/product-team/scripts/pt-integrity.sh" verify "$(pwd -P)"; echo "exit=$?"
```
- 0: fine.
- 1: protected files were changed. For each `changed:`/`removed:` path:
  `git checkout <snapshot_commit> -- "<path>"`; for each `added:` path:
  `git rm -q --cached --ignore-unmatch -- "<path>"; rm -f -- "<path>"`.
  Commit "restore protected files", re-run verify (must be 0), warn the user
  ("pt-builder changed <files>; restored"), and SendMessage the agent: those
  files are protected; if a test seems wrong vs the spec, report it to the
  lead instead.
- 2 or 3 (any other non-zero): not verified. Stop, tell the user, do not
  re-snapshot to make it pass.

## Step 4 — Build and review, per phase (stages `build:<n>`, `review:<n>`)

For each phase in the spec, in order:

1. `pt-builder`: phase number and its ACs and D-n, branch `pt/<slug>`, QA
   assumptions, "apply .product-team/design-tokens.css exactly (copy it
   verbatim; no ad hoc token overrides) and follow design.md", and for plain
   projects "add `node --test` unit tests for any JS logic and an npm `test`
   script". Integrity check. If its reply lists "Blocked / questions" (a
   test that looks wrong vs the spec) → ask pt-qa to check that test against
   the spec (re-snapshot rule), then continue the builder. A missing or wrong
   token → SendMessage pt-designer (Gate 1 rule applies), commit "design:
   <why>", re-snapshot.
2. `round = 1`. Start the local server (see "Local server"). Dispatch
   together, in one message: `pt-reviewer` (phase, ACs, base, round 1/5) and
   `pt-design-reviewer` (phase, ACs and D-n, base, round 1/5, URL, the
   phase's routes as `home,<route>,…`), each with: "Lead relay this run: do
   not SendMessage the builder; report findings to the lead; the lead
   continues you for re-checks." Wait for both.
3. Record every finding in `findings` (mapped severity, `status: open`; for
   `DR-n` also `screenshot` and `selector`) and the design verdict per width
   in `design_review` (with `commit` = `git rev-parse --short HEAD`). Both `clean` and `match` → stop the server, next
   phase. Else one fix round: SendMessage the builder ("reply to the lead
   only; do not SendMessage the reviewers") the open Critical/Important rows
   of both (plus cheap Minor ones if you choose) → integrity check → rebuild
   and restart the server if the project has a build step → for each
   `disputed` row read its evidence (you may re-run it, read-only) →
   SendMessage each reviewer the builder's rows for its own findings: "round
   r+1/5, re-check". Update statuses from the reviewers (`fixed` only when
   the evidence passes now: for `DR-n`, a new screenshot and metric).
4. **Disputes:** if the reviewer keeps a finding the builder disputed, you
   rule on the evidence: `dispute.ruling = "upheld"` (stays open, builder must
   fix) or `"dismissed"` (`status: "dismissed"`, reason recorded). Record it
   either way.
5. The round counter is shared by both reviewers (one fix round = one
   builder pass for all their findings). After round 5 with
   Critical/Important still open, or a design verdict that is not `match` at
   all 3 widths → stop (Loop cap).

## Step 5 — Refine (stage `refine`)

`pt-refiner` with base and all reviewer redundancy hints (and the changed
parts, for existing sites). Integrity check. Confirm `jq .green
.product-team/state.json` is `true` and `npx playwright test
--project=chromium` exits 0. A red result → SendMessage the refiner to undo
its change (cap applies).

## Step 6 — Security (stage `security`)

Start the site locally for headers (see "Local server"). `pt-security` with
base, spec, URL. Findings into state. Critical/Important → builder
(SendMessage, or a fresh pt-builder if needed) → integrity check →
SendMessage pt-security "re-check" (rounds 1..5).

## Step 7 — QA verify (stage `qa`)

Local production server (below). `pt-qa` mode `verify` with the URL and
`CHROME_PATH` if set. Record its PRD table and `Q-n` findings. Failures →
builder → integrity check → SendMessage pt-qa "re-verify" (rounds 1..5).
Apply the re-snapshot rule whenever QA changed tests.

Then fill `prd` from evidence only: 1 (ACs and D-n), 4–9, 11, 13 (visible) from pt-qa;
10, 13 (code) from pt-security; 2 from `green == true` plus your own run of
the checks; 3 from the jq count in production-ready.md; 12 from pt-release
(Step 8); 5 also needs every `design_review` phase `match` at all 3
widths. `na` only where the approved spec has a line
`- PRD-<n> n/a: <reason>` (`grep -E '^- PRD-[0-9]+ n/a:'`).
Any `fail` → back to the builder (same loop).

**Local server:** build if there is a build script (`npm run build`), then
serve the output on a free port in the background (`npm run start`/`preview`
if defined, else `python3 -m http.server <port> --directory <dir or .>`);
wait until `curl -s -o /dev/null -w '%{http_code}' http://localhost:<port>/`
gives 200. Stop servers you started (by PID) when the step ends.

**Final design check (stage `design-final`, after `qa`).** Take the last
recorded design review commit:
`c="$(jq -r '[.design_review[]?.commit // empty] | last // empty' .product-team/state.json)"`.
Re-run the design review when `c` is empty (none recorded) **or**
`git diff --name-only "$c" HEAD -- '*.css' '*.scss' '*.html' '*.jsx' '*.tsx' '*.vue' '*.svelte' '*.astro' '*.njk' '*.hbs' '*.ejs' 'views/**' 'components/**' 'templates/**'`
prints anything or fails. Re-run = pt-design-reviewer once on the local
production build with `phase final` and every route; record
`design_review.final` (with `commit` = `git rev-parse --short HEAD`).
Findings → builder → integrity check → re-check, same loop and cap. If any
fix round changed a file, run pt-qa `verify` once more afterwards (same
URL; failures go back through the Step 7 loop). Otherwise copy the last
phase's result into `design_review.final` with a note.

## Step 8 — Release (stages `preview`, `gate2`, `deploy`, `postdeploy`)

1. `git status --porcelain` must be empty (run files are in
   `.gitignore`; commit anything else first). `pt-release` mode `preview`; ask it to leave the server running
   for Gate 2. Record PRD-12 preview part, `gates.preview.url`.
2. **Gate 2.** Show the preview URL and the full PRD table (13 rows: result
   + evidence) and open Minor findings. AskUserQuestion "Approve production
   deploy?" options **Approve deploy** / **Not yet** (deploy target `none`:
   "Approve release (local demo, nothing is deployed)"). Not yet → ask what
   to change, loop back to the right step. Approved → `gates.preview`
   `{approved:true, at, url, approved_by}`.
3. Deploy (only after approval; never in bench mode; skip for target
   `none`): run the exact production command pt-release gave. Then
   `pt-release` mode `postdeploy <live URL>`. Failure → show the rollback
   steps and ask the user before doing anything.
4. Stop the preview server pt-release left running (its PID).

## Step 9 — Report (stages `report`, `done`)

1. Write `.product-team/report.md` from the template in state.md: all 13
   PRD rows with evidence, the Design section (direction, tokens, D-n
   results, design review per phase and width, screenshots folder,
   proposals and their answers), findings table (incl. dismissed with
   reason, Minor `wontfix` with reason), pre-existing issues, decisions
   needed, rollback, cost and time. `git add .product-team/report.md && git commit -qm "product team report"`.
2. Final check, all must hold: `jq .green` is `true`; every `prd` key
   `"1"`…`"13"` is `pass` or `na`; zero open critical/important findings
   (`DR-n` included); every `design_review` entry, `final` included, is
   `match`;
   `pt-integrity.sh verify` exits 0. If not, the result line says "not
   production ready" and why.
3. GitHub (only if `git remote get-url origin` is on github.com; never in
   bench mode): offer to add an e2e workflow and make it a required check on
   `main`. Act only on the user's explicit yes, per repo.
4. `stage: "done"`. Tell the user: result, branch, preview/live URL, report
   path, open decisions.
