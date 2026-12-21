# product-team

A small team of [Claude Code](https://code.claude.com/docs/en/overview) agents that takes a website from a written brief to a tested, production-ready release, plus the benchmark that tells you when it is worth using.

```
/product-team path/to/brief.md
```

## Is it better than plain Claude Code?

At design, in our tests. At catching bugs, no.

| Job | Setup | Hidden tests | Design /100 | Cost (USD, list price) |
|---|---|---|---|---|
| Physio booking site, from nothing | **product-team** | 37/37 | 75.0 | 9.36 |
| | plain Claude Code | 37/37 | 64.5 | 2.61 |
| Café site with 10 planted bugs, plus a feature | **product-team** | 28/28, 10/10 bugs | 65.0 | 5.89 |
| | plain Claude Code | 28/28, 10/10 bugs | 57.5 | 1.08 |

This is one build per setup per job, with design scored by an AI judge, so treat it as a signal and not proof. The current team was also designed after we saw the first round of physio results. All scores, corrections and limits are in [docs/benchmark-results.md](docs/benchmark-results.md).

**Use it** for a full site where design, approvals and a written report matter. **Use plain Claude Code** for small features and fixes: it cost 3.6 to 5.5 times less here.

The first version had up to nine agents. It cost $37.07 on the physio job and did no better, so most of them were removed. It is still available at the tag `full-team-v1`.

## How it works

```
brief -> plan and design -> [you approve] -> build -> test + design review
      -> fix (up to 3 rounds) -> finish line -> preview -> [you approve] -> live
```

| Role | Job | Limit |
|---|---|---|
| Lead (your session) | Plans, dispatches, decides, reports | Told not to edit app code |
| `pt-builder` | Builds the approved plan | Can't edit the plan or browser tests |
| `pt-tester` | Tries to break the site in WebKit, Chromium and Firefox | Can't read the app source |
| `pt-design-reviewer` | Reviews real phone and desktop screenshots | Read-only |
| `pt-security` | Checks logins, payments, admin areas and sensitive data | Read-only; runs only when needed |

The agents' limits are enforced by hooks, not only by prompts:

- [`protect-paths.sh`](hooks/protect-paths.sh) blocks each agent from files outside its role.
- [`guard-deploy.sh`](hooks/guard-deploy.sh) blocks agents from running production deploys.
- [`require-green.sh`](hooks/require-green.sh) sends the builder back while lint, types or unit tests fail. It gives up after five tries and records that the checks are not passing.

The hooks inspect commands with heuristics. They catch mistakes; they are **not a security sandbox**. The [finish line](skills/product-team/references/production-ready.md) lists what must be proven before a site counts as done.

## Install

You need macOS, Claude Code, `git`, `jq` and Node.js. Linux is untested.

```sh
git clone https://github.com/Jayveeer/product-team.git ~/product-team
bash ~/product-team/scripts/install.sh
```

The repo has to be at `~/product-team`, because the agents find their hooks there. The installer adds symlinks to `~/.claude/agents` and `~/.claude/skills`, and won't overwrite files of yours with the same names. Restart Claude Code, open your project folder and run `/product-team` with a brief.

To remove it: `bash ~/product-team/scripts/uninstall.sh`

## Repository layout

| Folder | Contents |
|---|---|
| `skills/product-team` | The `/product-team` command the lead follows |
| `agents` | The four agent definitions |
| `hooks` | The guard scripts |
| `kit` | Browser checks copied into each site |
| `scripts` | Install, verification and screenshot tools |
| `bench` | Benchmark jobs, hidden tests, runner and scorer |
| `tests` | Tests for all of the above |

The benchmark's "hidden" tests are public here. Agents under test must not be able to read them, so the runner locks them away during a run.

## Contributing

Contributions are welcome, including first ones. See [CONTRIBUTING.md](CONTRIBUTING.md) and the issues labelled `good first issue`. Benchmark results where this team loses are as useful as ones where it wins.

## Who made this

Built with Claude Code by [Jayveer](https://github.com/Jayveeer), a freelance developer who makes business software and websites for small companies, including production management, clinic management, insurance paperwork and healthcare supply. That client work is private and is not part of this repository.

## Licence

[MIT](LICENSE)
