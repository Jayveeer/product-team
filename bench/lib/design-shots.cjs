#!/usr/bin/env node
// Screenshots for the blind design score (bench/design-rubric.md shot set).
//
// Usage: node design-shots.cjs <task> <base-url> <out-dir> <node_modules-dir>
//   node_modules-dir: where `playwright` lives (score.sh passes the judge's,
//   read-only; nothing else of the judge is read).
//
// Chromium, full page, after network idle + document.fonts.ready, widths 1440
// and 375 as the rubric lists. Files are shot-01.png, shot-02.png ... in a fixed
// order shuffled with a seed from the task name, so names hint at nothing.
// <out-dir>/manifest.json maps each file to page and width; it is for the
// scorer only and is never given to the judge. A page that cannot be found is
// shot at its best-guess address, and a page that fails to load is shot as it
// is, so the judge sees the failure. Exit 0 when every shot file was written.
'use strict';
const fs = require('fs');
const path = require('path');

const [task, base, outDir, nm] = process.argv.slice(2);
const SETS = {
  'a-booking': [
    ['home', 1440], ['home', 375], ['services', 1440], ['services', 375],
    ['book', 1440], ['book', 375], ['book-error', 1440], ['book-error', 375], ['team', 375],
  ],
  'b-dashboard': [['dashboard', 1440], ['dashboard', 375], ['dashboard-sorted-filtered', 1440]],
  'c-fix-extend': [
    ['home', 1440], ['home', 375], ['menu', 1440], ['menu', 375],
    ['events', 1440], ['events', 375], ['events-kids', 1440],
  ],
};
if (!task || !base || !outDir || !nm || !SETS[task]) {
  console.error('usage: design-shots.cjs <a-booking|b-dashboard|c-fix-extend> <base-url> <out-dir> <node_modules-dir>');
  process.exit(2);
}
let chromium;
try {
  ({ chromium } = require(path.join(path.resolve(nm), 'playwright')));
} catch (e) {
  console.error(`design-shots: cannot load playwright from ${nm}: ${e.message}`);
  process.exit(2);
}

// --- seeded shuffle (FNV-1a hash of the task name -> mulberry32) ---------------
function seedOf(s) {
  let h = 2166136261;
  for (const c of s) { h ^= c.charCodeAt(0); h = Math.imul(h, 16777619) >>> 0; }
  return h;
}
function mulberry32(a) {
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
const order = SETS[task].slice();
const rnd = mulberry32(seedOf(`bench-design:${task}`));
for (let i = order.length - 1; i > 0; i--) {
  const j = Math.floor(rnd() * (i + 1));
  [order[i], order[j]] = [order[j], order[i]];
}

// --- page discovery by link text (same idea as the judge, written independently)
const baseUrl = new URL(base);
const PAGE_RX = {
  services: /services|prices/i,
  team: /team/i,
  book: /book|appointment/i,
  menu: /menu/i,
  events: /events?/i,
};
const GUESS = { // best-guess addresses when no link matches
  services: 'services', team: 'team', book: 'book', menu: 'menu.html', events: 'events.html',
};

async function settle(page) {
  try { await page.waitForLoadState('networkidle', { timeout: 10000 }); } catch { /* keep going */ }
  try { await page.evaluate(() => document.fonts && document.fonts.ready.then(() => true)); } catch { /* error page */ }
}

async function go(page, url) {
  try { await page.goto(url, { waitUntil: 'load', timeout: 15000 }); } catch { /* shot as is */ }
  await settle(page);
}

async function discover(browser) {
  const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const page = await ctx.newPage();
  await go(page, base);
  let links = [];
  try {
    links = await page.$$eval('a[href]', (as) => as.map((a) => ({
      href: a.href, text: `${a.textContent || ''} ${a.getAttribute('aria-label') || ''}`.replace(/\s+/g, ' ').trim(),
    })));
  } catch { /* no page */ }
  await ctx.close();
  const same = links.filter((l) => { try { return new URL(l.href).origin === baseUrl.origin; } catch { return false; } });
  const found = {};
  for (const [name, rx] of Object.entries(PAGE_RX)) {
    const hit = same.find((l) => rx.test(l.text)) || same.find((l) => rx.test(new URL(l.href).pathname));
    found[name] = hit ? hit.href.split('#')[0] : new URL(GUESS[name], base).toString();
  }
  found.home = base;
  found.dashboard = base;
  return found;
}

// --- interactions ---------------------------------------------------------------
async function submitEmpty(page) {
  try {
    const form = page.locator('form').first();
    if (await form.count()) {
      const btn = form.locator('button[type=submit], input[type=submit], button:not([type])').first();
      if (await btn.count()) await btn.click({ timeout: 3000 });
      else await form.evaluate((f) => (f.requestSubmit ? f.requestSubmit() : f.submit()));
    }
  } catch { /* nothing to submit */ }
  await page.waitForTimeout(600);
}

async function sortAndFilter(page) {
  try { // first sortable column header
    const h = page.locator('th button, th[aria-sort], [role=columnheader] button, [role=columnheader][aria-sort]').first();
    if (await h.count()) await h.click({ timeout: 3000 });
  } catch { /* no sort */ }
  try { // first non-default option of the first select, else the first filter control
    const sel = page.locator('select').first();
    if (await sel.count()) {
      const opts = await sel.evaluate((s) => Array.from(s.options).map((o, i) => ({ i, v: o.value, sel: o.selected })));
      const pick = opts.find((o) => !o.sel);
      if (pick) await sel.selectOption({ index: pick.i }, { timeout: 3000 });
    } else {
      const ctl = page.locator('input[type=radio]:not(:checked), [aria-pressed=false]').first();
      if (await ctl.count()) await ctl.click({ timeout: 3000 });
    }
  } catch { /* no filter */ }
  await settle(page);
}

async function kidsFilter(page) {
  for (const role of ['button', 'radio', 'tab']) {
    try {
      const c = page.getByRole(role, { name: /kid/i }).first();
      if (await c.count()) { await c.click({ timeout: 3000 }); break; }
    } catch { /* try next */ }
  }
  await settle(page);
}

(async () => {
  fs.mkdirSync(outDir, { recursive: true });
  const browser = await chromium.launch();
  const pages = await discover(browser);
  const manifest = { task, base, shots: [] };
  let ok = true;
  for (let i = 0; i < order.length; i++) {
    const [name, width] = order[i];
    const file = `shot-${String(i + 1).padStart(2, '0')}.png`;
    const ctx = await browser.newContext({ viewport: { width, height: 900 } });
    const page = await ctx.newPage();
    const root = name.split('-')[0] === 'book' ? 'book' : name.startsWith('events') ? 'events' : name.startsWith('dashboard') ? 'dashboard' : name;
    const url = pages[root] || base;
    await go(page, url);
    if (name === 'book-error') await submitEmpty(page);
    if (name === 'dashboard-sorted-filtered') await sortAndFilter(page);
    if (name === 'events-kids') await kidsFilter(page);
    try {
      await page.screenshot({ path: path.join(outDir, file), fullPage: true, timeout: 30000 });
    } catch (e) {
      ok = false;
      console.error(`design-shots: ${file} (${name}@${width}) failed: ${e.message}`);
    }
    manifest.shots.push({ file, page: name, width, url });
    await ctx.close();
  }
  await browser.close();
  fs.writeFileSync(path.join(outDir, 'manifest.json'), JSON.stringify(manifest, null, 2));
  process.exit(ok ? 0 : 1);
})().catch((e) => { console.error(`design-shots: ${e.message}`); process.exit(1); });
