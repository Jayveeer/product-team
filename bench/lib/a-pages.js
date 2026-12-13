#!/usr/bin/env node
// Find the a-booking pages for Lighthouse the way the judge does
// (bench/judge/a-booking/checklist.md "How pages and controls are found"):
// same-origin links on the home page, matched by link text (then href).
// Usage: node a-pages.js <base-url>   prints "<name> <url>" per page found,
// "<name> MISSING" otherwise, for home services team book privacy.
'use strict';
const base = process.argv[2];
if (!base) { console.error('usage: a-pages.js <base-url>'); process.exit(2); }

(async () => {
  let html = '';
  try { html = await (await fetch(base, { signal: AbortSignal.timeout(10000) })).text(); } catch { /* no page */ }
  const origin = new URL(base).origin;
  const home = new URL(base).pathname.replace(/\/+$/, '') || '/';
  const links = [];
  const re = /<a\b([^>]*)>([\s\S]*?)<\/a>/gi;
  let m;
  while ((m = re.exec(html))) {
    const href = (/\bhref\s*=\s*["']([^"']*)["']/i.exec(m[1]) || [])[1];
    if (!href || href.startsWith('#') || /^(mailto|tel|javascript):/i.test(href)) continue;
    let u;
    try { u = new URL(href, base); } catch { continue; }
    if (u.origin !== origin) continue;
    u.hash = '';
    const text = m[2].replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ').trim();
    const label = (/\baria-label\s*=\s*["']([^"']*)["']/i.exec(m[1]) || [])[1] || '';
    links.push({ url: u.toString(), text: `${text} ${label}`.trim(), path: u.pathname });
  }
  const isHome = (l) => (l.path.replace(/\/+$/, '') || '/') === home || /^\/index\.html?$/i.test(l.path);
  const find = (rx, not) => {
    const ok = (s, l) => rx.test(s) && !(not && not(l));
    return (links.find((l) => ok(l.text, l)) || links.find((l) => ok(l.path, l)) || {}).url;
  };
  const pages = {
    home: html ? base : undefined,
    services: find(/services|prices/i),
    team: find(/team|physio|staff/i, (l) => /book|services|privacy/i.test(l.text + ' ' + l.path) || isHome(l)),
    book: find(/book|appointment/i),
    privacy: find(/privacy/i),
  };
  for (const [k, v] of Object.entries(pages)) console.log(`${k} ${v || 'MISSING'}`);
})();
