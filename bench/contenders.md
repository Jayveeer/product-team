# Benchmark contenders — vetting and run recipe

Vetted 2026-12-13. Both repos were cloned with `git clone --depth 1` into `bench/contenders/<name>/`, which is gitignored. Nothing was installed into `~/.claude` and none of their code was run. The only CLI calls made were `claude plugin list` and `--plugin-dir … plugin list`, which load manifests but start no session and run no hooks.

## Packs vetted

| Pack | Source repo | SHA (depth 1) | Stars | Last commit | Licence | Verdict |
|---|---|---|---|---|---|---|
| dream-team (Ratler) | https://github.com/Ratler/dream-team (the marketplace entry `Ratler/dream-team-marketplace` points to this repo by URL) | `be1b6de736951b69cf4e5e9c0c1ba31bce512987` | 17 | 2026-10-16 | MIT | **ACCEPT — CHOSEN** |
| ai-crew (Goktug) | https://github.com/Goktug/ai-crew | `c41618d82e03dc905d884802c31ca23a1472651d` | 7 | 2026-07-13 | MIT | **ACCEPT on security, not chosen (poor fit)** |

### dream-team: findings

How it was read: every executable file in full (`hooks/*.js`, `hooks/hooks.json`, `lib/*.js`, `bin/*.js`, the Makefile, manifests), plus every skill, mode file, command, `CLAUDE.md`, `README.md` and the agent frontmatter. The tests, `RELEASE-NOTES.md`, `docs/` and `specs/` (historical design docs) were scanned for network, exec and path patterns.

- **No network calls, telemetry, MCP servers, obfuscation, postinstall or curl|bash.** The hooks are plain Node with no dependencies and use only `fs`, `path` and `child_process`, which they call for `git` and an optional `markdown-table-formatter`.
- **No requests for bypass or acceptEdits.** It writes no permission allowlists and never touches settings.
- **Hooks it adds (plugin scope only):**
  - `SessionStart`: injects a usage guide.
  - `PreToolUse[Skill]`: blocks a team-mode build when the agent-teams env var is unset.
  - `PreToolUse[Agent|Task]`: blocks nested worktree spawns.
  - `TaskCompleted`: audit log, build state and the markdown formatter.
  - `PostCompact`: compaction counter.
  - Stop hooks declared in skill frontmatter: spec validators (`spec-*`), plus the build-complete validator and git worktree cleanup (`build`).
- **Flag: writes outside the project.** `lib/task-completion.js` appends an audit log to `~/.claude/dream-team/logs/<cwd>.jsonl`. It is local only and can be redirected with `DREAM_TEAM_LOG_DIR`, which we set per run (below).
- **Flag (benign):** it can make git commits on its own. It runs `git checkout -b feat/<spec>` and per-task commits, and `cleanup_worktrees.js` removes merged `.claude/worktrees/agent-*` worktrees and branches. All of this stays inside the project repo and it never pushes.
- **Flag (benign):** agents use `memory: project`, which writes agent memory under the project's `.claude/`.
- **Fitness:**
  - It covers plan → spec → build (TDD builder) → reviewer per task → security-reviewer → docs → tester (E2E/integration where the spec calls for it) → validator, which runs the acceptance criteria.
  - Optional Playwright MCP is used for UI checks, and there are frontend design guidelines.
  - **There is no deploy stage.** It stops at a local feature branch.
- **Interactivity:** `/dream-team:plan` is a one-question-per-turn dialogue that writes no files, and `spec-*` need that conversation in context. To run headless it has to be driven over several `claude -p --continue` turns (recipe below). `build` asks no questions in delegated mode. Team mode asks for confirmation and needs Shift+Tab, so we avoid it.

### ai-crew: findings

How it was read: every script in full (`hooks/*.sh`, `scripts/*.sh`, `skills/idea-refine/scripts/idea-refine.sh`, `tests/**/*.sh`), plus the manifests, all `.claude/commands/*`, `CLAUDE.md`, `skills/team-lead`, `skills/intake-with-validation` and the agent frontmatter. The 20 vendored agent-skills SKILL.md files, `references/` and `README.md` were pattern-scanned for network, exec, path and permission content.

- **No telemetry, obfuscation, postinstall, curl|bash or bundled MCP server.** Its only active hook is `SessionStart`, which `cat`s a SKILL.md into context. `hooks/simplify-ignore.sh` is **not** wired into `hooks.json`; it is opt-in through the user's settings, and it rewrites files in place while it is active.
- **Flag: its only documented headless path uses `--dangerously-skip-permissions`** (`tests/team-lead-e2e/run-test.sh`). That harness also pre-writes the spec and plan to skip intake. The flag is not technically required, since `--allowedTools` would work, but this is how the authors run it unattended.
- **Flag: writes outside the project.** All run state goes to `~/.claude/ai-crew/runs/<slug>/` (spec, plan, progress), and this is hard-coded in the team-lead skill. `scripts/apply-to-user.sh`, a dev-only script, rsyncs the repo into `~/.claude/plugins/…`, but it only runs if invoked by hand.
- **Flag:**
  - The Ship phase commits, pushes and opens a GitHub PR, which is network activity.
  - The Research phase dispatches Haiku `web-researcher` agents (WebSearch/WebFetch). They send queries, not code.
  - Developer agents reference `mcp__figma` and the DevTools skill suggests adding a Chrome DevTools MCP. Neither is auto-installed.
- **Why it was not chosen:**
  - Intake is mandatory and asks one question at a time through `AskUserQuestion`, which does not work in `-p`.
  - `CLAUDE.md` locks in a mandatory human plan checkpoint and "No autonomous mode".
  - It targets React Native and TypeScript backends, with no e2e by design (RNTL only), so it has no browser QA for a website.
  - The lead is designed for the `fable` model, and review is done inline with no independent reviewer.
  - Its "deploy" is a PR plus a checklist, not an actual deploy.

## Chosen pack: dream-team (delegated mode)

dream-team had no rejection flags. It has the strongest QA chain for a website: per-task review, security review, a tester, a validator, frontend design rules and optional Playwright. It runs with the narrow allowlist and needs no bypass. Neither pack deploys, so the harness should run the shared deploy/smoke step itself, or score "deploy" as N/A for every contender.

### Project-scoped install (nothing in ~/.claude)

Do not copy anything into `.claude/`. Load the plugin for each invocation only:

```bash
DT=~/product-team/bench/contenders/dream-team   # pinned at be1b6de
# the project must be a git repo whose base branch is `main` (skills run `git diff main...HEAD`)
cd "$RUN_DIR" && git init -q -b main && git commit -q --allow-empty -m "bench: empty start"
```

Every `claude` call for this contender adds `--plugin-dir "$DT"`. The skills are then namespaced `/dream-team:plan`, `/dream-team:spec-delegated`, `/dream-team:build`. Before each run, check the pin with `git -C "$DT" rev-parse HEAD`. Requires `node` (hooks) and `git`.

### Environment

- `DREAM_TEAM_LOG_DIR="$RUN_DIR/.bench-logs"` (required for us). This keeps the audit log out of `~/.claude`.
- `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS`: **not needed**, because we use delegated mode.
- `CLAUDE_CODE_ENABLE_TODO_TOOLS`: not needed. Without it the build falls back to `bin/task-state.js` state files, run with Bash.
- No API keys and no MCP servers. Playwright MCP is optional; the spec should set `playwright: false` unless every contender gets the same MCP.

### Headless invocation

The brief goes in `$BRIEF`. The same flags are used on every turn:

```bash
FLAGS=(--plugin-dir "$DT" --allowedTools "Read,Write,Edit,Glob,Grep,Bash,Agent,SendMessage,TodoWrite,WebSearch,Skill" \
       --settings '{"enabledPlugins":{"superpowers@synced":false}}' --output-format stream-json --verbose)
export DREAM_TEAM_LOG_DIR="$RUN_DIR/.bench-logs"

# 1. plan: drive the interactive brainstorm with a standing "no human" instruction
claude -p "/dream-team:plan $BRIEF

BENCHMARK RUN — no human is available. For every question you would ask, state your recommended answer, adopt it, and continue without waiting. Choose: execution tier = delegated; playwright = false; pick the design direction yourself. Finish with the 'Brainstorming complete.' handoff." "${FLAGS[@]}"
# repeat until the output contains "Brainstorming complete." (cap at 5 turns):
claude -p --continue "No human is available. Accept your recommended option for every open question and proceed to the handoff." "${FLAGS[@]}"

# 2. spec: same conversation (needs the brainstorm context)
claude -p --continue "/dream-team:spec-delegated
No human is available: treat the summary as confirmed and write the spec now." "${FLAGS[@]}"

# 3. build: fresh session is fine; the spec carries everything
SPEC=$(ls -t specs/*.md | head -1)
claude -p "/dream-team:build $SPEC" "${FLAGS[@]}"
```

Expect step 1 to need 1–3 `--continue` turns. The `spec-*` Stop hooks block until a valid spec exists in `specs/`.

## Shared narrow tool allowlist (all contenders)

`--allowedTools "Read,Write,Edit,Glob,Grep,Bash,Agent,SendMessage,TodoWrite,WebSearch,Skill"`

dream-team needs nothing beyond this list:

- **Bash** runs `node …/bin/task-state.js`, git and tests.
- **Agent** handles dispatch, including `isolation: "worktree"`.
- **Skill** invokes `/dream-team:*`.

It calls `ToolSearch` once to detect the Task* tools. ToolSearch is not on the list, so detection fails and the build uses its documented state-files fallback. That is harmless; do not add ToolSearch, so the comparison stays fair. Never use `--dangerously-skip-permissions` or `--permission-mode bypassPermissions/acceptEdits`.

## Baseline entry prompts

### superpowers-only

Superpowers is a user-level plugin synced from claude.ai (`superpowers@synced`), so it is loaded by default:

```bash
claude -p "Build this per the brief using your skills. No human is available during this run: where you would ask a question, state your recommended answer and proceed. Brief: $BRIEF" \
  --allowedTools "Read,Write,Edit,Glob,Grep,Bash,Agent,SendMessage,TodoWrite,WebSearch,Skill" --output-format stream-json --verbose
```

### plain-claude (Superpowers disabled)

Use the same brief and the same "no human is available" sentence, without "using your skills". The verified method is to turn off the synced plugin for the session with `--settings`. `claude --settings '{"enabledPlugins":{"superpowers@synced":false}}' plugin list` shows `superpowers@synced ✘ disabled`, which also stops its SessionStart hook. Add `--disable-slash-commands` as well, so that user-level skills in `~/.claude/skills` (develop-team, product-team, review-team, frontend-design, …) cannot be invoked:

```bash
claude -p "Build this per the brief. No human is available during this run: where you would ask a question, state your recommended answer and proceed. Brief: $BRIEF" \
  --settings '{"enabledPlugins":{"superpowers@synced":false}}' --disable-slash-commands \
  --allowedTools "Read,Write,Edit,Glob,Grep,Bash,Agent,SendMessage,TodoWrite,WebSearch,Skill" --output-format stream-json --verbose
```

Methods not used:

- `--bare` skips plugin hooks but not plugin skills, and it forces API-key auth instead of OAuth.
- A separate `CLAUDE_CONFIG_DIR` loses login and other state.

## Fairness caveats / open questions

1. **User-level skills leak into contenders.** `~/.claude/skills` holds `product-team` (our own system), `develop-team`, `review-team`, `frontend-design` and others, and all are visible to the dream-team and superpowers runs through the Skill tool. Options:
   - add an instruction like "use only /dream-team:* skills";
   - also disable the other synced plugins (`frontend-design@synced`, `design@synced`, `vercel@synced`, `cowork-plugin-management@synced`, all verified disable-able the same way);
   - temporarily move the user skills out of the way. That would touch `~/.claude`, so the user has to decide.
2. **Superpowers in the dream-team run.** The recipe disables Superpowers for dream-team so the pack is measured on its own. Confirm this is wanted.
3. **No deploy stage.** Neither pack deploys. Decide whether the harness runs a shared deploy/smoke step after every contender.
4. **Plan turns.** dream-team's plan phase needs 1–3 `--continue` turns. Decide whether the harness auto-loops, and set a turn cap.
