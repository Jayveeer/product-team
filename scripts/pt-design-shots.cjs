#!/usr/bin/env node
// pt-design-reviewer's screenshot + measure tool. Uses the project's own
// Playwright (node_modules/@playwright/test in the current directory).
//
// Usage: node pt-design-shots.cjs --base <url> --out <dir> --pages <home,book>
//          [--engines webkit,chromium,firefox] [--widths 375,768,1440]
// Writes, per page/engine/width, into <dir>:
//   <page>-<engine>-<width>.png          full page
//   <page>-<engine>-<width>-hover.png    first visible link/button hovered
//   <page>-<engine>-<width>-focus.png    after one Tab
//   <page>-<engine>-<width>-error.png    first form submitted empty (if a form)
//   metrics.json  [{page, engine, width, overflowX, scrollWidth, innerWidth,
//                   bodyFontPx, smallTargets:[{selector,w,h}],
//                   focus:[{selector,visible,outlinePx,boxShadow}],
//                   offOriginFonts:[url], blockedRequests:[method url]}]
// Non-GET requests are aborted (no form data leaves the page). <page> is the
// route with slashes turned into dashes; "/" is "home". Pages are routes
// relative to --base: `home` (or `/`) is the root, `book` (or `/book`) is
// /book. Pass `home`, not a lone `/`: the guard hook reads `/` as the
// filesystem root and blocks the command.
// Exit: 0 ok; 1 a page failed to load; 2 usage error or no Playwright.
'use strict';
const fs = require('fs');
const path = require('path');

function usage(msg) {
  if (msg) console.error('pt-design-shots: ' + msg);
  console.error('usage: node pt-design-shots.cjs --base <url> --out <dir> --pages <home,book> [--engines webkit,chromium,firefox] [--widths 375,768,1440]');
  process.exit(2);
}

const args = {};
const argv = process.argv.slice(2);
for (let i = 0; i < argv.length; i += 2) {
  if (!argv[i].startsWith('--') || argv[i + 1] === undefined) usage('bad argument ' + argv[i]);
  args[argv[i].slice(2)] = argv[i + 1];
}
if (!args.base || !args.out || !args.pages) usage(argv.length ? 'need --base, --out and --pages' : '');
const list = (s) => s.split(',').map((x) => x.trim()).filter(Boolean);
const pages = list(args.pages).map((p) => (p === 'home' ? '/' : p.startsWith('/') ? p : '/' + p));
const engines = list(args.engines || 'webkit,chromium,firefox');
const widths = list(args.widths || '375,768,1440').map(Number);
if (widths.some((w) => !Number.isInteger(w) || w <= 0)) usage('--widths must be positive integers');
if (engines.some((e) => !['webkit', 'chromium', 'firefox'].includes(e))) usage('--engines: webkit, chromium, firefox');

let pw;
try {
  pw = require(require.resolve('@playwright/test', { paths: [process.cwd()] }));
} catch (e) {
  console.error('pt-design-shots: @playwright/test not found in ' + process.cwd() + '/node_modules (the lead installs it at preflight)');
  process.exit(2);
}

const slug = (p) => (p.replace(/^\/+|\/+$/g, '').replace(/[^A-Za-z0-9._-]+/g, '-') || 'home');

// Runs in the page: measurements.
function measure() {
  const sel = (el) => {
    const parts = [];
    for (let n = el; n && n.nodeType === 1 && parts.length < 3; n = n.parentElement) {
      let s = n.tagName.toLowerCase();
      if (n.id) { parts.unshift(s + '#' + n.id); break; }
      const cls = [...n.classList].slice(0, 2);
      if (cls.length) s += '.' + cls.join('.');
      const sib = n.parentElement ? [...n.parentElement.children].filter((c) => c.tagName === n.tagName) : [];
      if (sib.length > 1) s += ':nth-of-type(' + (sib.indexOf(n) + 1) + ')';
      parts.unshift(s);
    }
    return parts.join(' > ');
  };
  const visible = (el) => {
    const r = el.getBoundingClientRect();
    const cs = getComputedStyle(el);
    return r.width > 0 && r.height > 0 && cs.visibility !== 'hidden' && cs.display !== 'none';
  };
  const targets = [...document.querySelectorAll('a[href], button, input:not([type=hidden]), select, textarea, [role=button], summary')]
    .filter(visible);
  const smallTargets = targets
    .map((el) => { const r = el.getBoundingClientRect(); return { selector: sel(el), w: Math.round(r.width), h: Math.round(r.height) }; })
    .filter((t) => t.w < 44 || t.h < 44);
  return {
    scrollWidth: document.documentElement.scrollWidth,
    innerWidth: window.innerWidth,
    overflowX: document.documentElement.scrollWidth > window.innerWidth,
    bodyFontPx: parseFloat(getComputedStyle(document.body).fontSize),
    smallTargets,
    targetCount: targets.length,
  };
}

// Runs in the page: the focused element's focus indicator.
function focusInfo() {
  const el = document.activeElement;
  if (!el || el === document.body) return null;
  const cs = getComputedStyle(el);
  const outlinePx = cs.outlineStyle === 'none' ? 0 : parseFloat(cs.outlineWidth) || 0;
  const boxShadow = cs.boxShadow && cs.boxShadow !== 'none' ? cs.boxShadow : '';
  let s = el.tagName.toLowerCase();
  if (el.id) s += '#' + el.id;
  else if (el.classList.length) s += '.' + [...el.classList].slice(0, 2).join('.');
  return { selector: s, outlinePx, boxShadow, visible: outlinePx >= 2 || boxShadow !== '' };
}

(async () => {
  fs.mkdirSync(args.out, { recursive: true });
  const origin = new URL(args.base).origin;
  const results = [];
  let failed = 0;
  for (const engine of engines) {
    const browser = await pw[engine].launch();
    try {
      for (const width of widths) {
        for (const route of pages) {
          const ctx = await browser.newContext({ viewport: { width, height: 900 } });
          const page = await ctx.newPage();
          const blockedRequests = [];
          const offOriginFonts = [];
          await page.route('**/*', (r) => {
            const req = r.request();
            if (req.method() !== 'GET' && req.method() !== 'HEAD') { blockedRequests.push(req.method() + ' ' + req.url()); return r.abort(); }
            if (['font', 'stylesheet'].includes(req.resourceType()) && new URL(req.url()).origin !== origin) offOriginFonts.push(req.url());
            return r.continue();
          });
          const base = path.join(args.out, slug(route) + '-' + engine + '-' + width);
          const rec = { page: route, engine, width };
          try {
            const resp = await page.goto(new URL(route, args.base).href, { waitUntil: 'load' });
            rec.status = resp ? resp.status() : null;
            await page.screenshot({ path: base + '.png', fullPage: true });
            Object.assign(rec, await page.evaluate(measure));
            const hov = page.locator('a[href]:visible, button:visible').first();
            if (await hov.count()) { await hov.hover(); await page.screenshot({ path: base + '-hover.png' }); }
            rec.focus = [];
            for (let i = 0; i < Math.min(rec.targetCount || 0, 15); i++) {
              await page.keyboard.press('Tab');
              const f = await page.evaluate(focusInfo);
              if (f) rec.focus.push(f);
              if (i === 0) await page.screenshot({ path: base + '-focus.png' });
            }
            const form = page.locator('form').first();
            if (await form.count()) {
              await page.goto(new URL(route, args.base).href, { waitUntil: 'load' });
              const submit = form.locator('button[type=submit], button:not([type]), input[type=submit]').first();
              if (await submit.count()) await submit.click();
              else await form.evaluate((f) => f.requestSubmit());
              await page.screenshot({ path: base + '-error.png', fullPage: true });
            }
          } catch (e) {
            rec.error = String(e.message || e).split('\n')[0];
            failed++;
          }
          rec.offOriginFonts = offOriginFonts;
          rec.blockedRequests = blockedRequests;
          results.push(rec);
          await ctx.close();
        }
      }
    } finally {
      await browser.close();
    }
  }
  fs.writeFileSync(path.join(args.out, 'metrics.json'), JSON.stringify(results, null, 2) + '\n');
  console.log('pt-design-shots: ' + results.length + ' page views, ' + failed + ' failed -> ' + args.out);
  process.exit(failed ? 1 : 0);
})().catch((e) => { console.error('pt-design-shots: ' + (e.message || e)); process.exit(1); });
