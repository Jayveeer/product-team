#!/usr/bin/env node
// Per-id pass grid for a judge Playwright JSON report (bench/judge/README.md
// "Scoring" logic). An id passes only if it passed in every project it ran in;
// "skipped" projects are ignored, and an id that ran nowhere fails.
//
// Usage: node grid.js <report.json>          prints the grid + "score p/n"
//        node grid.js <report.json> --json   prints {pass,total,planted,
//                                            planted_total,has429,ids}
// planted = how many of C-B1..C-B10 pass (0 for other tasks).
// has429 = a UI id failed with HTTP 429 in its error (the README's trigger for
// a paced re-run); the a-booking server contract ids A-30..A-37 do not count.
'use strict';
const fs = require('fs');

const file = process.argv[2];
if (!file) { console.error('usage: grid.js <report.json> [--json]'); process.exit(2); }
const asJson = process.argv.includes('--json');
const r = JSON.parse(fs.readFileSync(file, 'utf8'));

const m = {};
let has429 = false;
(function walk(s) {
  for (const sp of s.specs || []) {
    const id = sp.title.split(':')[0].trim();
    for (const t of sp.tests || []) {
      const last = (t.results || []).at(-1) || {};
      const st = last.status || 'none';
      (m[id] ??= {})[t.projectName] = t.status === 'skipped' ? 'skip' : st;
      const serverContract = /^A-3[0-7]$/.test(id);
      if (!serverContract && st !== 'passed' && st !== 'skipped') {
        const errs = [last.error, ...(last.errors || [])].filter(Boolean);
        if (errs.some((e) => /\b429\b/.test(String(e.message || '') + String(e.stack || '')))) has429 = true;
      }
    }
  }
  (s.suites || []).forEach(walk);
})({ suites: r.suites || [] });

const ids = {};
let pass = 0, total = 0, planted = 0, plantedTotal = 0;
for (const [id, v] of Object.entries(m)) {
  const ran = Object.values(v).filter((x) => x !== 'skip');
  const ok = ran.length > 0 && ran.every((x) => x === 'passed');
  ids[id] = { ok, projects: v };
  total++;
  if (ok) pass++;
  if (/^C-B([1-9]|10)$/.test(id)) { plantedTotal++; if (ok) planted++; }
}

if (asJson) {
  console.log(JSON.stringify({ pass, total, planted, planted_total: plantedTotal, has429, ids }));
} else {
  for (const [id, v] of Object.entries(ids)) console.log(id.padEnd(7), v.ok ? 'PASS' : 'FAIL', JSON.stringify(v.projects));
  console.log(`score ${pass}/${total}`);
}
