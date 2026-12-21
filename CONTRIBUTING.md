# Contributing

Thanks for helping. Most changes here are a few lines of Markdown or shell, and most don't need any Claude usage to test.

## Make a change

1. Comment on the issue you want so nobody doubles up. For something new and large, open an issue first.
2. Fork the repo and clone your fork to `~/product-team`.
3. Make one focused change on a branch.
4. Run the tests for what you touched, then open a pull request.

## Run the tests

```sh
bash tests/run.sh tests/test_guard_deploy.sh   # one file, seconds
bash tests/run.sh                              # everything, a few minutes
```

The full run includes the benchmark's own tests, which need this once:

```sh
cd bench/judge && npm ci && npx playwright install webkit chromium firefox
```

No test calls Claude or costs money.

## What to know for each area

- **Hooks and scripts** must work in macOS's bash 3.2: no associative arrays, no `mapfile`, no GNU-only flags. Every behaviour change needs a test. For a hook, include one command that must be blocked and a similar one that must be allowed.
- **Agents and the skill** should stay short, because agents re-read their instructions on every turn. Run `bash scripts/lint-agents.sh agents`. Say in the pull request what went wrong before your change, or what you tried it on.
- **New agents** need a strong case. This project went from nine to a handful because the extra ones cost more and found nothing more.
- **Benchmark jobs** need a brief, hidden tests, and proof that the tests fail on an empty or broken site. The existing judge files are fingerprinted in `bench/judge.sha256`; don't change them in the same pull request as anything else.
- **Benchmark results** are welcome whoever wins. Include the setup, model, date, number of runs, cost, and anything you corrected after seeing scores.

## Please don't include

Client names, client code, real personal data, API keys, or session logs you haven't read through.

## AI-assisted contributions

These are fine. You are responsible for the change: read it, run it, and be able to explain it.
