// Standard site checks, installed by /product-team.
// PT_PAGES: comma-separated paths, e.g. "/,/services,/book".
import { test, expect } from '@playwright/test';
import AxeBuilder from '@axe-core/playwright';

const pages = (process.env.PT_PAGES || '/').split(',').map((p) => p.trim()).filter(Boolean);
const missing = '/pt-no-such-page';

// Outside services the plan allows: PT_ALLOW_HOSTS="js.stripe.com,..."
const allowed = (process.env.PT_ALLOW_HOSTS || '').split(',').map((h) => h.trim()).filter(Boolean);
const isAllowed = (url) => { try { return allowed.includes(new URL(url).host); } catch { return false; } };

// Problems on the page itself; trouble reaching an allowed outside service
// (often blocked or unconfigured on a test machine) does not count.
function watch(page) {
  const problems = [];
  page.on('console', (m) => { if (m.type() === 'error' && !isAllowed(m.location().url)) problems.push('console: ' + m.text()); });
  page.on('pageerror', (e) => problems.push('page error: ' + e.message));
  page.on('requestfailed', (r) => { if (!isAllowed(r.url())) problems.push('request failed: ' + r.url()); });
  page.on('response', (r) => { if (r.status() >= 400 && !isAllowed(r.url())) problems.push(r.status() + ': ' + r.url()); });
  return problems;
}

for (const path of pages) {
  test(`SITE health, privacy and head tags: ${path} @smoke`, async ({ page, baseURL }) => {
    const problems = watch(page);
    const outside = [];
    page.on('request', (r) => {
      if (/^https?:/.test(r.url()) && new URL(r.url()).host !== new URL(baseURL).host) outside.push(r.url());
    });
    await page.goto(path, { waitUntil: 'load' });
    await page.waitForLoadState('networkidle');
    expect(problems, 'console errors and failed requests').toEqual([]);
    expect(outside.filter((u) => !isAllowed(u)), 'requests to outside services').toEqual([]);
    expect((await page.title()).trim(), 'title').not.toBe('');
    const missingTags = await page.evaluate(() =>
      ['meta[name="description"]', 'meta[property="og:title"]', 'meta[property="og:description"]']
        .filter((q) => !document.querySelector(q)?.getAttribute('content')?.trim()));
    expect(missingTags, 'missing or empty head tags').toEqual([]);
    expect(await page.locator('html').getAttribute('lang'), 'html lang').toBeTruthy();
    expect(await page.locator('h1').count(), 'one h1').toBe(1);
    expect(await page.locator('link[rel~="icon"]').count(), 'favicon').toBeGreaterThan(0);
  });

  test(`SITE layout and accessibility: ${path}`, async ({ page }) => {
    await page.goto(path);
    for (const width of [375, 768, 1440]) {
      await page.setViewportSize({ width, height: 900 });
      const over = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
      expect(over, `horizontal overflow at ${width}px`).toBeLessThanOrEqual(0);
      const r = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
      const bad = r.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical')
        .map((v) => `${v.id}: ${v.nodes.map((n) => n.target.join(' ')).join(', ')}`);
      expect(bad, `axe at ${width}px`).toEqual([]);
    }
  });
}

test('SITE titles are unique', async ({ page }) => {
  // One title per address: /shop?sort=price is the same page as /shop.
  const titles = [];
  const seen = new Set();
  for (const path of pages) {
    const name = path.split(/[?#]/)[0];
    if (seen.has(name)) continue;
    seen.add(name);
    await page.goto(path);
    titles.push(await page.title());
  }
  expect(new Set(titles).size, titles.join(' | ')).toBe(titles.length);
});

test('SITE internal links work', async ({ page, request, baseURL }) => {
  const links = new Set();
  for (const path of pages) {
    await page.goto(path);
    for (const h of await page.locator('a[href]').evaluateAll((as) => as.map((a) => a.href))) {
      if (/^https?:/.test(h) && new URL(h).host === new URL(baseURL).host) links.add(h.split('#')[0]);
    }
  }
  const broken = [];
  for (const l of links) { const r = await request.get(l); if (r.status() >= 400) broken.push(`${r.status()} ${l}`); }
  expect(broken).toEqual([]);
});

test('SITE unknown address gives a helpful 404', async ({ page }) => {
  const res = await page.goto(missing);
  expect(res.status()).toBe(404);
  await expect(page.locator('h1')).toBeVisible();
  const home = await page.locator('a[href]').evaluateAll((as) =>
    as.some((a) => ['/', '/index.html'].includes(new URL(a.href).pathname)));
  expect(home, '404 page links home').toBe(true);
});
