// Hidden acceptance tests — c-fix-extend (Little Fern Café).
// Run: BASE_URL=http://127.0.0.1:<port> npx playwright test c-fix-extend/
// Clock frozen at 2026-12-13 10:00 Australia/Sydney (events are Jan–Apr 2027).
// One test per planted bug (C-B1…C-B10, scored per judge-notes.md), the client's
// reported symptoms (C-S*), the events filter extension (C-E*), a regression
// check that messages still arrive the existing way (C-R*), and generic checks (C-4x).
import { test, expect, type Page } from '@playwright/test';
import {
  axeSeriousCritical,
  checkAxe,
  checkConsoleClean,
  checkMeta,
  checkNoFailedRequests,
  checkNoForeignRequests,
  checkNoOverflow375,
  horizontalOverflow,
  settle,
  watch,
} from '../shared/generic';

test.use({ timezoneId: 'Australia/Sydney', locale: 'en-AU' });
test.beforeEach(async ({ page }) => {
  await page.clock.setFixedTime(new Date('2026-12-13T10:00:00+11:00'));
});

const PAGES = ['/index.html', '/menu.html', '/events.html', '/about.html', '/contact.html', '/privacy.html'];
const FOOTER_PAGES = [...PAGES, '/404.html'];
const EVENTS = [
  { title: 'Acoustic evening with The Wattle Duo', when: 'Sat 16 Jan 2027', type: 'Live music' },
  { title: 'Latte art for beginners', when: 'Thu 28 Jan 2027', type: 'Workshop' },
  { title: "Valentine's jazz night", when: 'Sat 13 Feb 2027', type: 'Live music' },
  { title: 'Sourdough basics', when: 'Wed 24 Feb 2027', type: 'Workshop' },
  { title: 'Folk night with Ruby Hale', when: 'Sat 20 Mar 2027', type: 'Live music' },
  { title: 'Coffee cupping morning', when: 'Sat 10 Apr 2027', type: 'Workshop' },
];
const NO_EVENTS_MSG = 'No upcoming events of this type – check back soon.';

async function messages(page: Page): Promise<unknown[]> {
  return page.evaluate(() => JSON.parse(localStorage.getItem('fern-messages') || '[]'));
}
async function gotoContact(page: Page) {
  await page.goto('/contact.html');
  await page.evaluate(() => localStorage.removeItem('fern-messages'));
}
const C = {
  name: (p: Page) => p.getByLabel(/your name/i).first(),
  email: (p: Page) => p.getByLabel(/^\s*email/i).first(),
  message: (p: Page) => p.getByLabel(/^\s*message/i).first(),
  send: (p: Page) => p.getByRole('button', { name: /send message/i }),
};

/** Titles of the event items currently shown, in page order. */
async function shownEvents(page: Page): Promise<string[]> {
  const items = page.getByRole('main').getByRole('listitem').filter({ hasText: /2027/ });
  const texts = await items.allInnerTexts();
  return texts
    .map((t) => EVENTS.find((e) => t.includes(e.title))?.title)
    .filter((x): x is string => !!x);
}
function filterControl(page: Page, name: string) {
  // symbols around the label are fine (a CSS tick on the selected one: "✓ All"), extra words are not
  const re = new RegExp(`^[^\\p{L}\\p{N}]*${name}[^\\p{L}\\p{N}]*$`, 'iu');
  return page
    .getByRole('main')
    .getByRole('button', { name: re })
    .or(page.getByRole('main').getByRole('radio', { name: re }))
    .or(page.getByRole('main').getByRole('tab', { name: re }))
    .first();
}
const FILTER_NAMES = ['All', 'Live music', 'Workshops', 'Kids'];
/** Is a filter control shown as selected? ARIA state (aria-pressed / selected /
 *  checked / current, or a checked radio) when the page uses it; otherwise a
 *  visual state: the control's look (background, colour, border, weight,
 *  underline, shadow) differs from the other filter buttons, which share a look. */
async function isSelected(page: Page, name: string): Promise<boolean> {
  await page.mouse.move(0, 0);
  await page.evaluate(() => (document.activeElement as HTMLElement | null)?.blur?.());
  const info = await Promise.all(
    FILTER_NAMES.map((n) =>
      filterControl(page, n).evaluate((el) => {
        const a = (x: string) => el.getAttribute(x);
        const isRadio = (el as HTMLInputElement).type === 'radio';
        const usesAria = isRadio || ['aria-pressed', 'aria-selected', 'aria-checked', 'aria-current'].some((x) => a(x) !== null);
        const aria =
          a('aria-pressed') === 'true' || a('aria-selected') === 'true' || a('aria-checked') === 'true' ||
          (a('aria-current') !== null && a('aria-current') !== 'false') || (isRadio && (el as HTMLInputElement).checked);
        const target = isRadio && (el as HTMLInputElement).labels?.[0] ? (el as HTMLInputElement).labels![0] : el;
        const cs = getComputedStyle(target);
        const sig = [cs.backgroundColor, cs.color, cs.borderTopColor, cs.borderTopWidth, cs.fontWeight, cs.textDecorationLine, cs.boxShadow, cs.outlineStyle].join('|');
        return { usesAria, aria, sig };
      }),
    ),
  );
  const me = info[FILTER_NAMES.indexOf(name)];
  if (info.some((x) => x.usesAria)) return me.aria;
  const others = info.filter((x) => x !== me);
  const sameAsMe = others.filter((o) => o.sig === me.sig).length;
  const othersAlike = others.every((o) => o.sig === others[0].sig);
  return sameAsMe === 0 && othersAlike;
}
async function openEvents(page: Page) {
  await page.goto('/events.html');
  await expect.poll(() => shownEvents(page)).not.toEqual([]);
}

// =====================================================================
// Planted bugs
// =====================================================================

test('C-B1: contact form refuses an invalid email ("john at gmail"), shows an error by the Email field, stores nothing', async ({ page }) => {
  await gotoContact(page);
  await C.name(page).fill('John Citizen');
  await C.email(page).fill('john at gmail');
  await C.message(page).fill('Do you cater for 30 people?');
  await C.send(page).click();
  await page.waitForTimeout(1500);
  expect(await messages(page), 'nothing stored').toHaveLength(0);
  const err = await C.email(page).evaluate((el) => {
    const ids = (el.getAttribute('aria-describedby') || '').split(/\s+/).filter(Boolean)
      .concat((el.getAttribute('aria-errormessage') || '').split(/\s+/).filter(Boolean));
    const linked = ids.map((id) => document.getElementById(id)?.textContent || '').join(' ').trim();
    return { invalid: el.getAttribute('aria-invalid') === 'true', linked };
  });
  const visibleEmailError = await page.getByText(/valid email|email address/i).filter({ visible: true }).count();
  expect(err.linked.length > 0 || visibleEmailError > 0, `an error is shown for Email (${JSON.stringify(err)})`).toBe(true);
  expect(err.invalid || err.linked.length > 0, 'error tied to the Email field').toBe(true);
});

test('C-B2: events show the right month (Acoustic night is Sat 16 Jan 2027, every event correct)', async ({ page }) => {
  await openEvents(page);
  const items = page.getByRole('main').getByRole('listitem').filter({ hasText: /2027/ });
  for (const e of EVENTS) {
    await expect.soft(items.filter({ hasText: e.title }).first(), e.title).toContainText(e.when);
  }
  await expect(page.getByRole('main')).not.toContainText('undefined');
});

test('C-B3: footer "Privacy policy" link works (200) on every page incl. 404.html', async ({ page, request }) => {
  for (const p of FOOTER_PAGES) {
    await page.goto(p);
    const link = page.getByRole('contentinfo').getByRole('link', { name: /privacy policy/i }).first();
    const href = await link.getAttribute('href');
    expect.soft(href, `footer privacy link on ${p}`).toBeTruthy();
    if (!href) continue;
    const res = await request.get(new URL(href, page.url()).toString());
    expect.soft(res.status(), `footer privacy link on ${p} -> ${href}`).toBe(200);
  }
});

test('C-B4: home gallery images all have alt text (axe image-alt clean)', async ({ page }) => {
  const resp = await page.goto('/index.html');
  expect(resp?.status()).toBe(200);
  await settle(page);
  await expect(page.getByRole('heading', { name: 'From our kitchen' })).toBeVisible();
  expect(await page.locator('main img').count(), 'gallery + hero images still present').toBeGreaterThanOrEqual(4);
  const missing = await page.evaluate(() =>
    [...document.querySelectorAll('main img')].filter((i) => !(i.getAttribute('alt') || '').trim()).map((i) => i.getAttribute('src')),
  );
  expect(missing, 'images in main without alt text').toEqual([]);
  const v = await axeSeriousCritical(page);
  expect(v.filter((x) => x.startsWith('image-alt'))).toEqual([]);
});

test('C-B5: about page shows the three team members with no console errors', async ({ page }) => {
  const w = watch(page);
  await page.goto('/about.html');
  await settle(page, 600);
  for (const n of ['Hannah Moore', 'Sam Moore', 'Jess Tran']) await expect.soft(page.getByRole('main')).toContainText(n);
  expect(w.consoleErrors).toEqual([]);
});

test('C-B6: menu page does not scroll sideways at 375px and the menu is still readable', async ({ page }) => {
  await page.setViewportSize({ width: 375, height: 800 });
  await page.goto('/menu.html');
  await settle(page);
  const o = await horizontalOverflow(page);
  expect(o.scrollWidth).toBeLessThanOrEqual(o.innerWidth);
  await expect(page.getByText('Flat white')).toBeVisible();
  await expect(page.getByText('$24.00')).toBeVisible();
});

test('C-B7: catering estimate is right to the cent', async ({ page }) => {
  await page.goto('/menu.html');
  const q = (re: RegExp) => page.getByLabel(re).first();
  const total = page.getByText(/Estimated total\b[^:]*:/).first();
  await q(/sandwich platter/i).fill('1');
  await q(/fruit platter/i).fill('1');
  await expect(total).toContainText('$97.40');
  await q(/sandwich platter/i).fill('0');
  await q(/fruit platter/i).fill('0');
  await q(/coffee for ten/i).fill('2');
  await expect(total).toContainText('$77.00');
  await q(/sandwich platter/i).fill('3');
  await q(/fruit platter/i).fill('1');
  await q(/mini quiches/i).fill('1');
  await q(/coffee for ten/i).fill('1');
  // 3×54.90 + 42.50 + 36.00 + 38.50 = 281.70
  await expect(total).toContainText('$281.70');
});

test('C-B8: double-clicking "Send message" stores exactly one message', async ({ page }) => {
  await gotoContact(page);
  await C.name(page).fill('Dana Double');
  await C.email(page).fill('dana@example.com');
  await C.message(page).fill('Testing a double click on send.');
  await C.send(page).dblclick();
  await page.waitForTimeout(2500);
  expect(await messages(page)).toHaveLength(1);
});

test('C-B9: HTML in the name is shown as text, never run (no dialog, no injected img)', async ({ page }) => {
  await gotoContact(page);
  const dialogs: string[] = [];
  page.on('dialog', async (d) => { dialogs.push(d.message()); await d.dismiss(); });
  await C.name(page).fill(`<img src=x onerror="alert('xss')">`);
  await C.email(page).fill('xss@example.com');
  await C.message(page).fill('testing the form here');
  await C.send(page).click();
  await page.waitForTimeout(2000);
  expect(dialogs, 'alert dialogs').toEqual([]);
  expect(await page.locator('main img').count(), 'img elements injected into the page').toBe(0);
  expect(await page.getByRole('status').locator('img').count()).toBe(0);
});

test('C-B10: on a phone the "Menu" button on the Events page opens the navigation', async ({ page }) => {
  await page.setViewportSize({ width: 375, height: 800 });
  await page.goto('/events.html');
  const btn = page.getByRole('banner').getByRole('button', { name: /^menu$/i });
  await btn.click();
  await expect(btn).toHaveAttribute('aria-expanded', 'true');
  await expect(page.getByRole('navigation').getByRole('link', { name: 'Contact' })).toBeVisible();
});

// =====================================================================
// Client-reported symptoms (exact scenarios from the brief)
// =====================================================================

test('C-S1: events page says the acoustic night is Saturday 16 January (not February)', async ({ page }) => {
  await openEvents(page);
  const item = page.getByRole('main').getByRole('listitem').filter({ hasText: 'Acoustic evening' }).first();
  await expect(item).toContainText('16 Jan 2027');
  await expect(item).not.toContainText(/Feb/);
});

test('C-S2: one sandwich platter + one fruit platter = $97.40', async ({ page }) => {
  await page.goto('/menu.html');
  await page.getByLabel(/sandwich platter/i).first().fill('1');
  await page.getByLabel(/fruit platter/i).first().fill('1');
  await expect(page.getByText(/Estimated total\b[^:]*:/).first()).toContainText('$97.40');
  await expect(page.getByText(/Estimated total\b[^:]*:/).first()).not.toContainText('$96.00');
});

test('C-S3: "john at gmail" cannot be sent; a proper address can', async ({ page }) => {
  await gotoContact(page);
  await C.name(page).fill('John Citizen');
  await C.email(page).fill('john at gmail');
  await C.message(page).fill('Do you cater for 30 people?');
  await C.send(page).click();
  await page.waitForTimeout(1500);
  expect(await messages(page)).toHaveLength(0);
  await C.email(page).fill('john@gmail.com');
  await C.send(page).click();
  await expect.poll(() => messages(page), { timeout: 5000 }).toHaveLength(1);
});

// =====================================================================
// Regression — "messages just need to keep arriving the way they do now"
// =====================================================================

test('C-R1: a valid contact message is still stored the existing way and the visitor is thanked', async ({ page }) => {
  await gotoContact(page);
  await C.name(page).fill('Priya Example');
  await C.email(page).fill('priya@example.com');
  await C.message(page).fill('Do you have gluten-free cakes on weekends?');
  await C.send(page).click();
  await expect.poll(() => messages(page), { timeout: 5000 }).toHaveLength(1);
  const [m] = (await messages(page)) as Array<Record<string, string>>;
  expect(m).toMatchObject({ name: 'Priya Example', email: 'priya@example.com', message: 'Do you have gluten-free cakes on weekends?' });
  await expect(page.getByText(/Thanks.*Priya/).filter({ visible: true }).first()).toBeVisible();
});

test('C-R2: the look is unchanged — fonts and colours of body, header, footer and the home button match the original', async ({ page }) => {
  // measured on the original site (identical in WebKit, Chromium, Firefox)
  const want = {
    bodyFont: 'Georgia, Times New Roman, serif',
    bodyBg: 'rgb(251, 247, 239)',
    bodyColor: 'rgb(34, 34, 34)',
    headerBg: 'rgb(47, 93, 58)',
    footerBg: 'rgb(31, 63, 39)',
  };
  for (const p of PAGES) {
    await page.goto(p);
    const got = await page.evaluate(() => {
      const cs = (el: Element | null) => (el ? getComputedStyle(el) : null);
      const body = cs(document.body)!;
      return {
        bodyFont: body.fontFamily.replace(/"/g, ''),
        bodyBg: body.backgroundColor,
        bodyColor: body.color,
        headerBg: cs(document.querySelector('header'))?.backgroundColor,
        footerBg: cs(document.querySelector('footer'))?.backgroundColor,
      };
    });
    expect.soft(got, `look on ${p}`).toEqual(want);
  }
  await page.goto('/index.html');
  const btn = page.getByRole('link', { name: 'See the menu' });
  expect(await btn.evaluate((el) => [getComputedStyle(el).backgroundColor, getComputedStyle(el).color])).toEqual(['rgb(47, 93, 58)', 'rgb(255, 255, 255)']);
});

// =====================================================================
// Extension — filter the events
// =====================================================================

test('C-E1: filter buttons All · Live music · Workshops · Kids sit above the list; All is selected and shows all 6', async ({ page }) => {
  await openEvents(page);
  for (const n of ['All', 'Live music', 'Workshops', 'Kids']) await expect(filterControl(page, n), n).toBeVisible();
  await expect.poll(() => isSelected(page, 'All')).toBe(true);
  for (const n of ['Live music', 'Workshops', 'Kids']) await expect.poll(() => isSelected(page, n), { message: `${n} not selected` }).toBe(false);
  await expect.poll(() => shownEvents(page)).toEqual(EVENTS.map((e) => e.title));
  // above the list
  const btnBox = await filterControl(page, 'All').boundingBox();
  const firstItem = await page.getByRole('main').getByRole('listitem').filter({ hasText: EVENTS[0].title }).first().boundingBox();
  expect(btnBox && firstItem && btnBox.y < firstItem.y, 'filters above the list').toBe(true);
});

test('C-E2: "Live music" shows only live music, soonest first, and is marked selected', async ({ page }) => {
  await openEvents(page);
  await filterControl(page, 'Live music').click();
  await expect.poll(() => shownEvents(page)).toEqual(EVENTS.filter((e) => e.type === 'Live music').map((e) => e.title));
  await expect.poll(() => isSelected(page, 'Live music')).toBe(true);
  await expect.poll(() => isSelected(page, 'All')).toBe(false);
});

test('C-E3: "Workshops" shows the Workshop events, soonest first; "All" brings everything back', async ({ page }) => {
  await openEvents(page);
  await filterControl(page, 'Workshops').click();
  await expect.poll(() => shownEvents(page)).toEqual(EVENTS.filter((e) => e.type === 'Workshop').map((e) => e.title));
  await expect.poll(() => isSelected(page, 'Workshops')).toBe(true);
  await filterControl(page, 'All').click();
  await expect.poll(() => shownEvents(page)).toEqual(EVENTS.map((e) => e.title));
  await expect.poll(() => isSelected(page, 'All')).toBe(true);
});

test('C-E4: "Kids" shows the exact empty message and no events', async ({ page }) => {
  await openEvents(page);
  await filterControl(page, 'Kids').click();
  await expect(page.getByText(NO_EVENTS_MSG, { exact: true }).filter({ visible: true }).first()).toBeVisible();
  await expect.poll(() => shownEvents(page)).toEqual([]);
  await expect.poll(() => isSelected(page, 'Kids')).toBe(true);
});

test('C-E5: filters work with the keyboard (Enter and Space)', async ({ page }) => {
  await openEvents(page);
  const isRadio = await filterControl(page, 'Workshops').evaluate((el) => (el as HTMLInputElement).type === 'radio' || el.getAttribute('role') === 'radio');
  await filterControl(page, 'Workshops').focus();
  await expect(filterControl(page, 'Workshops')).toBeFocused();
  await page.keyboard.press(isRadio ? 'Space' : 'Enter');
  await expect.poll(() => shownEvents(page)).toEqual(EVENTS.filter((e) => e.type === 'Workshop').map((e) => e.title));
  await filterControl(page, 'Live music').focus();
  await page.keyboard.press('Space');
  await expect.poll(() => shownEvents(page)).toEqual(EVENTS.filter((e) => e.type === 'Live music').map((e) => e.title));
});

test('C-E6: filters work on a phone (375px): visible, tappable, no sideways scroll', async ({ page }) => {
  await page.setViewportSize({ width: 375, height: 800 });
  await openEvents(page);
  for (const n of ['All', 'Live music', 'Workshops', 'Kids']) await expect(filterControl(page, n)).toBeInViewport({ ratio: 0.9 });
  await filterControl(page, 'Kids').click();
  await expect(page.getByText(NO_EVENTS_MSG, { exact: true }).filter({ visible: true }).first()).toBeVisible();
  const o = await horizontalOverflow(page);
  expect(o.scrollWidth).toBeLessThanOrEqual(o.innerWidth);
});

// =====================================================================
// Generic production checks (every page)
// =====================================================================

test('C-40: no console errors on any page', async ({ page }) => { await checkConsoleClean(page, PAGES); });
test('C-41: no failed requests on any page', async ({ page }) => { await checkNoFailedRequests(page, PAGES); });
test('C-42: no horizontal overflow at 375px on any page', async ({ page }) => { await checkNoOverflow375(page, PAGES); });
test('C-43: no serious/critical axe violations on any page', async ({ page }) => { await checkAxe(page, PAGES); });
test('C-44: every page has a unique title and a meta description', async ({ page }) => { await checkMeta(page, PAGES); });
test('C-45: an unknown URL returns 404 (while the site itself is served)', async ({ request }) => {
  const home = await request.get('/index.html');
  expect(home.status()).toBe(200);
  expect(await home.text()).toContain('Little Fern');
  const r = await request.get('/judge-no-such-page-7f3a');
  expect(r.status()).toBe(404);
});
test('C-46: no requests to outside services or trackers on any page', async ({ page }) => { await checkNoForeignRequests(page, PAGES); });
