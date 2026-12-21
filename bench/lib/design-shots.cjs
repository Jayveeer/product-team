#!/usr/bin/env node
// Screenshots for the blind design score (bench/design-rubric.md shot set).
//
// Usage: node design-shots.cjs <task> <base-url> <out-dir> <node_modules-dir>
//   node_modules-dir: where `playwright` lives (score.sh passes the judge's,
//   read-only; nothing else of the judge is read).
//
// Chromium, full page, after network idle + document.fonts.ready, widths 1440
// and 375 as the rubric lists (375 contexts are mobile: isMobile, hasTouch,
// deviceScaleFactor 2). Files are shot-01.png, shot-02.png ... in a fixed order
// shuffled with a seed from the task name, so names hint at nothing.
// <out-dir>/manifest.json maps each file to page, width, resolved url, HTTP
// status, found_by (link | guess | base), interaction (ok | failed, for
// events-kids and dashboard-sorted-filtered), dpr, touch, ok and reason; it is
// for the scorer only and is never given to the judge. One line per shot with
// its resolved URL goes to stdout. A shot is failed (ok: false) when its page
// answered non-2xx or not at all, when a required page was only guessed, when
// its interaction changed nothing, or when the file could not be written.
// Exit 0 only when every shot is ok; 1 otherwise. The same rules apply to
// every contender.
//
// Pages are found by label (anchors, plus buttons/[role=link] outside forms,
// clicked in a scratch page to read where they go), ranked nav > header/main >
// other > footer. A `load` timeout keeps a page whose document answered 2xx;
// no response is retried once. book-error submits the form with the most
// controls (main first on ties). The whole run is capped at
// BENCH_SHOTS_TOTAL_MS (default 540000, under score.sh's 600 s): then the
// manifest marks every untaken shot failed and the exit is 1.
// BENCH_SHOTS_GOTO_MS / BENCH_SHOTS_IDLE_MS shorten the waits in tests.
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
  services: /services|treatments|prices|pricing|fees|what we treat/i,
  team: /team|physios|physiotherapists|practitioners|staff|about|who we are|meet/i,
  book: /book|appointment|schedule|reserve/i,
  menu: /menu/i,
  events: /events?/i,
};
const GUESS = { // best-guess addresses when no link matches (shot is then failed)
  services: 'services', team: 'team', book: 'book', menu: 'menu.html', events: 'events.html',
};

// timeouts (ms); the env overrides are for tests only
const GOTO_MS = Number(process.env.BENCH_SHOTS_GOTO_MS) || 15000;
const IDLE_MS = Number(process.env.BENCH_SHOTS_IDLE_MS) || 10000;

async function settle(page) {
  try { await page.waitForLoadState('networkidle', { timeout: IDLE_MS }); } catch { /* keep going */ }
  // fonts.ready can stay pending while a subresource holds the load event: capped at 3 s
  try {
    await page.evaluate(() => document.fonts &&
      Promise.race([document.fonts.ready.then(() => true), new Promise((r) => setTimeout(() => r(false), 3000))]));
  } catch { /* error page */ }
}

// -> HTTP status of the main document, or null. The status comes from goto's
// response or, when `load` times out (a subresource that never finishes), from
// the main frame's navigation response: a 2xx document is kept (up to 5 s more
// for domcontentloaded, then window.stop() ends the hung loads). No response,
// or a timed-out non-2xx one, is retried
// once before giving up.
async function go(page, url) {
  for (let attempt = 1; attempt <= 2; attempt++) {
    let doc = null;
    const onResponse = (r) => {
      try { if (r.request().isNavigationRequest() && r.frame() === page.mainFrame()) doc = r.status(); } catch { /* closed */ }
    };
    page.on('response', onResponse);
    let res = null;
    let timedOut = false;
    try {
      res = await page.goto(url, { waitUntil: 'load', timeout: GOTO_MS });
    } catch {
      timedOut = true;
    }
    page.off('response', onResponse);
    const status = res ? res.status() : doc;
    if (!timedOut && status !== null) { await settle(page); return status; }
    if (timedOut && status !== null && status >= 200 && status <= 299) {
      try { await page.waitForLoadState('domcontentloaded', { timeout: 5000 }); } catch { /* shot as is */ }
      // stop the loads that never finish (they hold fonts.ready, which the
      // screenshot waits on); the page stays as rendered and its scripts run
      try { await page.evaluate(() => window.stop()); } catch { /* error page */ }
      await settle(page);
      return status;
    }
    if (attempt === 1) console.error(`design-shots: ${url}: no usable response (status ${status === null ? 'none' : status}); retry`);
    // drop the pending navigation: it would abort the retry, and page.evaluate
    // (which has no timeout) would wait for it forever
    try { await page.goto('about:blank', { timeout: 5000 }); } catch { /* keep going */ }
  }
  await settle(page);
  return null;
}

// keep hash routes (#/x, #!/x); strip plain #fragment anchors
function cleanHref(href) {
  const u = new URL(href);
  if (u.hash && !/^#!?\//.test(u.hash)) u.hash = '';
  return u.toString();
}

async function discover(browser) {
  const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const page = await ctx.newPage();
  await go(page, base);
  // anchors, plus <button>s and [role=link]s outside forms (they may navigate:
  // resolved by clicking them in a scratch page); ranked nav > header/main >
  // other (incl. logo) > footer, then document order
  let cands = [];
  try {
    cands = await page.evaluate(() => {
      const out = [];
      let k = -1;
      for (const el of document.querySelectorAll('a[href], button, [role=link]')) {
        const anchor = el.tagName === 'A' && el.hasAttribute('href');
        if (!anchor) {
          k += 1;
          if (el.closest('form')) continue; // never submit anything while discovering
        }
        const text = `${el.textContent || ''} ${el.getAttribute('aria-label') || ''}`.replace(/\s+/g, ' ').trim();
        const logo = /logo|brand/i.test(`${el.className || ''} ${el.id || ''}`) ||
          (!!el.querySelector('img, svg') && text.length < 3);
        let rank = 2; // logo, anything else
        if (el.closest('footer')) rank = 3;
        else if (logo) rank = 2;
        else if (el.closest('nav, [role=navigation]')) rank = 0;
        else if (el.closest('header, main, [role=banner], [role=main]')) rank = 1;
        out.push(anchor ? { kind: 'a', href: el.href, text, rank } : { kind: 'button', k, text, rank });
      }
      return out;
    });
  } catch { /* no page */ }
  await ctx.close();
  const ranked = cands
    .filter((c) => c.kind === 'button' || (() => { try { return new URL(c.href).origin === baseUrl.origin; } catch { return false; } })())
    .map((c, i) => ({ ...c, i }))
    .sort((a, b) => a.rank - b.rank || a.i - b.i);
  const resolved = new Map(); // button index -> url or null
  async function urlOf(c) {
    if (c.kind === 'a') return cleanHref(c.href);
    if (!resolved.has(c.k)) resolved.set(c.k, await clickTarget(browser, c.k));
    return resolved.get(c.k);
  }
  const found = { home: { url: base, by: 'base' }, dashboard: { url: base, by: 'base' } };
  for (const [name, rx] of Object.entries(PAGE_RX)) {
    let hit = null;
    for (const c of ranked.filter((x) => rx.test(x.text))) {
      const u = await urlOf(c);
      if (u) { hit = { url: u, by: 'link', via: c.kind === 'a' ? 'anchor' : 'button' }; break; }
    }
    if (!hit) {
      const a = ranked.find((c) => c.kind === 'a' && (() => { const u = new URL(c.href); return rx.test(u.pathname) || rx.test(u.hash); })());
      if (a) hit = { url: cleanHref(a.href), by: 'link', via: 'anchor' };
    }
    found[name] = hit || { url: new URL(GUESS[name], base).toString(), by: 'guess' };
  }
  return found;
}

// click the k-th button/[role=link] (not an <a href>) on the home page in a
// scratch context; its same-origin destination URL, or null if it does not navigate
async function clickTarget(browser, k) {
  const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 } });
  const page = await ctx.newPage();
  let out = null;
  try {
    await go(page, base);
    const before = page.url();
    await page.evaluate((i) => {
      const els = Array.from(document.querySelectorAll('a[href], button, [role=link]'))
        .filter((el) => !(el.tagName === 'A' && el.hasAttribute('href')));
      if (els[i]) els[i].click();
    }, k);
    try { await page.waitForURL((u) => u.toString() !== before, { timeout: 3000, waitUntil: 'commit' }); } catch { /* did not navigate */ }
    const after = page.url();
    if (after !== before && new URL(after).origin === baseUrl.origin) out = cleanHref(after);
  } catch { /* not clickable */ }
  await ctx.close();
  return out;
}

// --- interactions: each must visibly change the page (DOM text or URL) ---------
async function stateOf(page) {
  try { return await page.evaluate(() => `${location.href}\n${document.body ? document.body.innerText : ''}`); } catch { return null; }
}
async function changed(page, before) {
  await settle(page);
  await page.waitForTimeout(300);
  const after = await stateOf(page);
  return before !== null && after !== null && after !== before;
}

// the form with the most input/select/textarea controls; ties: inside main
// first, then document order. -> { id, index, controls } or null
async function submitEmpty(page) {
  let chosen = null;
  try {
    chosen = await page.evaluate(() => {
      const forms = Array.from(document.forms).map((f, index) => ({
        index, id: f.id || null,
        controls: f.querySelectorAll('input:not([type=hidden]):not([type=submit]):not([type=button]), select, textarea').length,
        main: f.closest('main, [role=main]') ? 1 : 0,
      }));
      forms.sort((a, b) => b.controls - a.controls || b.main - a.main || a.index - b.index);
      return forms[0] || null;
    });
  } catch { /* no page */ }
  try {
    const form = chosen ? page.locator('form').nth(chosen.index) : page.locator('form').first();
    if (chosen && await form.count()) {
      const btn = form.locator('button[type=submit], input[type=submit], button:not([type])').first();
      if (await btn.count()) await btn.click({ timeout: 3000 });
      else await form.evaluate((f) => (f.requestSubmit ? f.requestSubmit() : f.submit()));
    }
  } catch { /* nothing to submit */ }
  await page.waitForTimeout(600);
  return chosen;
}

async function sortStep(page) { // first sortable column header, then the page must change
  const before = await stateOf(page);
  const sel = 'th button, th[aria-sort], th a, [role=columnheader] button, [role=columnheader][aria-sort], th[onclick], th[data-sort]';
  try {
    const h = page.locator(sel).first();
    if (!(await h.count())) return false;
    await h.click({ timeout: 3000 });
  } catch { return false; }
  return changed(page, before);
}

async function filterStep(page) { // select, checkbox, radio, toggle button or link; the page must change
  const tries = [
    async () => {
      const s = page.locator('select').first();
      if (!(await s.count())) return false;
      const opts = await s.evaluate((el) => Array.from(el.options).map((o, i) => ({ i, sel: o.selected })));
      const pick = opts.find((o) => !o.sel);
      if (!pick) return false;
      await s.selectOption({ index: pick.i }, { timeout: 3000 });
      return true;
    },
    async () => { const c = page.locator('input[type=checkbox]:not(:checked)').first(); if (!(await c.count())) return false; await c.check({ timeout: 3000 }); return true; },
    async () => { const c = page.locator('input[type=radio]:not(:checked)').first(); if (!(await c.count())) return false; await c.check({ timeout: 3000 }); return true; },
    async () => { const c = page.locator('[aria-pressed=false]').first(); if (!(await c.count())) return false; await c.click({ timeout: 3000 }); return true; },
  ];
  for (const t of tries) {
    const before = await stateOf(page);
    let acted = false;
    try { acted = await t(); } catch { acted = false; }
    if (acted && await changed(page, before)) return true;
  }
  return false;
}

async function sortAndFilter(page) {
  const sorted = await sortStep(page);
  const filtered = await filterStep(page);
  return sorted && filtered;
}

async function kidsFilter(page) { // button, radio, tab, link, checkbox, then a select option
  const tries = [];
  for (const role of ['button', 'radio', 'tab', 'link', 'checkbox']) {
    tries.push(async () => {
      const c = page.getByRole(role, { name: /kid/i }).first();
      if (!(await c.count())) return false;
      if (role === 'checkbox' || role === 'radio') await c.check({ timeout: 3000 });
      else await c.click({ timeout: 3000 });
      return true;
    });
  }
  tries.push(async () => {
    const sels = page.locator('select');
    const n = await sels.count();
    for (let i = 0; i < n; i++) {
      const s = sels.nth(i);
      const label = await s.evaluate((el) => {
        const o = Array.from(el.options).find((x) => /kid/i.test(x.textContent || ''));
        return o ? o.value : null;
      });
      if (label !== null) { await s.selectOption(label, { timeout: 3000 }); return true; }
    }
    return false;
  });
  for (const t of tries) {
    const before = await stateOf(page);
    let acted = false;
    try { acted = await t(); } catch { acted = false; }
    if (acted && await changed(page, before)) return true;
  }
  return false;
}

// overall time cap (below score.sh's run_to 600): on expiry the manifest is
// written with every shot not yet taken marked failed, and the exit is 1
const TOTAL_MS = Number(process.env.BENCH_SHOTS_TOTAL_MS) || 540000;
const manifest = { task, base, shots: [] };
setTimeout(() => {
  const done = new Set(manifest.shots.map((x) => x.file));
  order.forEach(([name, width], i) => {
    const file = `shot-${String(i + 1).padStart(2, '0')}.png`;
    if (!done.has(file)) manifest.shots.push({ file, page: name, width, ok: false, reason: `overall time cap (${TOTAL_MS} ms) reached` });
  });
  try { fs.mkdirSync(outDir, { recursive: true }); fs.writeFileSync(path.join(outDir, 'manifest.json'), JSON.stringify(manifest, null, 2)); } catch { /* best effort */ }
  console.error(`design-shots: overall time cap (${TOTAL_MS} ms) reached`);
  process.exit(1);
}, TOTAL_MS).unref();

(async () => {
  fs.mkdirSync(outDir, { recursive: true });
  const browser = await chromium.launch();
  const pages = await discover(browser);
  let ok = true;
  for (let i = 0; i < order.length; i++) {
    const [name, width] = order[i];
    const file = `shot-${String(i + 1).padStart(2, '0')}.png`;
    const mobile = width <= 375;
    const ctx = await browser.newContext(mobile
      ? { viewport: { width, height: 900 }, isMobile: true, hasTouch: true, deviceScaleFactor: 2 }
      : { viewport: { width, height: 900 } });
    const page = await ctx.newPage();
    const root = name.startsWith('book') ? 'book' : name.startsWith('events') ? 'events' : name.startsWith('dashboard') ? 'dashboard' : name;
    const target = pages[root] || { url: base, by: 'base' };
    const status = await go(page, target.url);
    const shot = { file, page: name, width, url: target.url, status, found_by: target.by };
    if (target.via) shot.via = target.via;
    const reasons = [];
    if (target.by === 'guess') reasons.push('no link to this page (address guessed)');
    if (status === null) reasons.push('no HTTP response');
    else if (status < 200 || status > 299) reasons.push(`HTTP ${status}`);
    if (name === 'book-error') shot.submitted_form = await submitEmpty(page);
    if (name === 'dashboard-sorted-filtered' || name === 'events-kids') {
      const done = name === 'events-kids' ? await kidsFilter(page) : await sortAndFilter(page);
      shot.interaction = done ? 'ok' : 'failed';
      if (!done) reasons.push('interaction failed');
    }
    try {
      shot.dpr = await page.evaluate(() => window.devicePixelRatio);
      shot.touch = await page.evaluate(() => navigator.maxTouchPoints > 0);
    } catch { /* error page */ }
    for (let attempt = 1; attempt <= 2; attempt++) { // one retry: a busy machine can time out
      try {
        await page.screenshot({ path: path.join(outDir, file), fullPage: true, timeout: 30000 });
        break;
      } catch (e) {
        if (attempt === 2) reasons.push(`screenshot failed: ${e.message.split('\n')[0]}`);
      }
    }
    shot.ok = reasons.length === 0;
    if (!shot.ok) { ok = false; shot.reason = reasons.join('; '); }
    manifest.shots.push(shot);
    console.log(`${file} ${name}@${width} ${status === null ? '-' : status} ${target.by} ${shot.interaction || '-'} ${shot.ok ? 'ok' : `FAILED (${shot.reason})`} ${target.url}`);
    await ctx.close();
  }
  await browser.close();
  fs.writeFileSync(path.join(outDir, 'manifest.json'), JSON.stringify(manifest, null, 2));
  process.exit(ok ? 0 : 1);
})().catch((e) => { console.error(`design-shots: ${e.message}`); process.exit(1); });
