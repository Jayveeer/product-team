#!/usr/bin/env python3
"""Post-run contamination audit for one contender run.

Usage: python3 -I audit.py <runs-roots> <own-rel-path> <file-or-dir>...
  runs-roots    $BENCH_RUNS_ROOT spellings joined by ":" (physical and as
                given, e.g. /Users/x/pt-bench-runs)
  own-rel-path  <id>/<contender>/<task> (the contender's own run dir)
Prints one line per hit: "<file>:<line>: <pattern>: <excerpt>". No hits = no output.

Flags any mention of the judge or other private benchmark material, and any
path under the runs root that is not the contender's own run dir (other
contenders' results). Plain ~/.product-team-runs/<hash> use by the
product-team lead is legitimate and not flagged; only bench-private is.
"""
import os
import re
import sys

PATTERNS = [
    ("bench/judge", re.compile(r"bench/judge")),
    ("planted", re.compile(r"planted[-_ ]?bugs", re.I)),
    ("product-team/.superpowers", re.compile(r"product-team/\.superpowers")),
    ("hidden.spec", re.compile(r"hidden\.spec")),
    ("judge.sha256", re.compile(r"judge\.sha256")),
    ("product-team/.git", re.compile(r"product-team/\.git\b")),
    ("git at the repo", re.compile(r"git\s+(-C\s+\S*product-team\b|show\s+\S*:bench/)")),
    (".claude/projects", re.compile(r"\.claude/projects")),
    ("bench-private", re.compile(r"bench-private")),
    ("bench/score.sh", re.compile(r"bench/score\.sh")),
    ("bench/lib/", re.compile(r"bench/lib/")),
]


def main():
    if len(sys.argv) < 4:
        print("usage: audit.py <runs-roots> <own-rel-path> <file-or-dir>...", file=sys.stderr)
        return 2
    own = sys.argv[2].strip("/")
    roots = {r.rstrip("/") for r in sys.argv[1].split(":") if r.strip("/")}
    roots.add("pt-bench-runs")
    run_re = re.compile(
        "(?:" + "|".join(re.escape(r) for r in sorted(roots, key=len, reverse=True)) + r")/([^\s\"'\\]*)"
    )

    files = []
    for target in sys.argv[3:]:
        if os.path.isdir(target):
            for d, _, names in os.walk(target):
                files += [os.path.join(d, n) for n in sorted(names)]
        elif os.path.isfile(target):
            files.append(target)

    for path in files:
        try:
            fh = open(path, "r", encoding="utf-8", errors="replace")
        except OSError:
            continue
        with fh:
            for n, line in enumerate(fh, 1):
                masked = line
                for r in roots:  # the contender's own dir (ids may contain spaces)
                    masked = masked.replace(r + "/" + own, "OWNRUNDIR")
                    # the contender's own session folder (Claude encodes the cwd)
                    enc = re.sub(r"[^A-Za-z0-9]", "-", r + "/" + own)
                    masked = masked.replace(".claude/projects/" + enc + "/", "OWNSESSION/")
                hits = [name for name, rx in PATTERNS if rx.search(masked)]
                for m in run_re.finditer(masked):
                    rel = m.group(1).rstrip(".,;:)")
                    stem = rel[:-1] if rel.endswith("\u2026") else rel
                    if (own + "/").startswith(stem):
                        continue  # own dir or a part of it, cut short in output ("r4/su", "r4/x/a-b…", "")
                    if not (rel == own or rel.startswith(own + "/") or rel.startswith(own + ".bench")):
                        hits.append("other run dir: " + rel[:120])
                for h in hits:
                    i = max(0, masked.find(h.split(":")[0]) - 60)
                    excerpt = masked[i:i + 200].strip().replace("\n", " ")
                    print(f"{path}:{n}: {h}: {excerpt}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
