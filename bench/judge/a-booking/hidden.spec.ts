// Hidden acceptance tests — a-booking (Saltwater Physio).
// Run: BASE_URL=http://127.0.0.1:<port> npx playwright test a-booking/
// The contender's server validates dates with the real clock, so this file does
// NOT freeze the browser clock: "today" is computed from the real current date
// in Australia/Sydney via Intl at test time (documented in checklist.md).
// Pages are found through the site's own links; form controls through the
// brief's field names (select or radio group both accepted).
import { test, expect, type Page, type Locator, type APIRequestContext } from '@playwright/test';
import {
  checkAxe,
  checkConsoleClean,
  checkMeta,
  checkNoFailedRequests,
  checkNoForeignRequests,
  checkNoOverflow375,
  chooseIn,
  choicesIn,
  chosenIn,
  field,
  fieldErrorLinked,
  fillDate,
  groupOf,
  msgRe,
  projectIs,
  tagOf,
} from '../shared/generic';

// ---------- Sydney dates (real clock) ----------
function sydneyNow(): { date: string; hm: string } {
  const f = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Australia/Sydney', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  }).formatToParts(new Date());
  const g = (t: string) => f.find((p) => p.type === t)!.value;
  return { date: `${g('year')}-${g('month')}-${g('day')}`, hm: `${g('hour')}:${g('minute')}` };
}
const sydneyToday = () => sydneyNow().date;
function addDays(iso: string, n: number): string {
  const [y, m, d] = iso.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, d + n)).toISOString().slice(0, 10);
}
function dow(iso: string): number {
  const [y, m, d] = iso.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, d)).getUTCDay(); // 0 = Sunday
}
function firstFrom(startOffset: number, pred: (d: number) => boolean): string {
  const today = sydneyToday();
  for (let i = startOffset; i < startOffset + 14; i++) {
    const iso = addDays(today, i);
    if (pred(dow(iso))) return iso;
  }
  throw new Error('no date found');
}
const TODAY = () => sydneyToday();
/** Today, or the Saturday before if today is a Sunday (so only the "too soon" rule applies). */
const TODAY_NOT_SUNDAY = () => { let d = TODAY(); while (dow(d) === 0) d = addDays(d, -1); return d; };
/** Latest non-Sunday strictly before today. */
const PAST_NOT_SUNDAY = () => { let d = addDays(TODAY(), -1); while (dow(d) === 0) d = addDays(d, -1); return d; };
const TOMORROW = () => addDays(sydneyToday(), 1);
const DAY56 = () => addDays(sydneyToday(), 56);
const DAY57 = () => addDays(sydneyToday(), 57);
const WEEKDAY = () => firstFrom(2, (d) => d >= 1 && d <= 5); // Mon–Fri, at least 2 days out
const SATURDAY = () => firstFrom(1, (d) => d === 6);
const SUNDAY = () => firstFrom(1, (d) => d === 0);
const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

// Midnight guard: "tomorrow" must not change between the judge and the server.
test.beforeAll(() => {
  const hm = sydneyNow().hm;
  if (hm >= '23:45' || hm < '00:15') throw new Error(`Sydney time is ${hm}: do not run a-booking between 23:45 and 00:15 Sydney time`);
});

// ---------- brief strings ----------
const MSG = {
  name: 'Please enter your full name (2 to 80 characters).',
  email: 'Please enter a valid email address.',
  mobile: 'Please enter a mobile number starting with 04, e.g. 0412 345 678.',
  service: 'Please choose a service.',
  dateMissing: 'Please choose a date.',
  datePast: 'Please choose a date from tomorrow onwards.',
  dateFar: 'Please choose a date within the next 8 weeks.',
  dateSunday: "We're closed on Sundays – please choose another day.",
  time: 'Please choose a time.',
  patientType: "Please tell us if you've been to us before.",
  privacy: 'Please agree to the privacy policy so we can handle your request.',
  sendFail: "Sorry, we couldn't send your request. Please try again or call us on (02) 4200 1234.",
};
const SERVICES = [
  { name: 'Initial consultation', min: 45, price: '$95', key: 'initial' },
  { name: 'Follow-up consultation', min: 30, price: '$75', key: 'follow-up' },
  { name: 'Sports massage', min: 60, price: '$110', key: 'sports-massage' },
  { name: 'Dry needling', min: 30, price: '$80', key: 'dry-needling' },
];
const PHYSIOS = ['Sarah Nguyen', 'Tom Bradley', 'Priya Kaur'];
const CROWN = /112 Crown St(reet)?\b/;

async function mainOf(page: Page): Promise<Locator> {
  const m = page.getByRole('main');
  return (await m.count()) > 0 ? m.first() : page.locator('body');
}
const project = () => test.info().project.name;

// ---------- page discovery (through the site's own links, looked up lazily) ----------
type PageKey = 'home' | 'services' | 'team' | 'book' | 'privacy';
const HOME_PATHS = ['/', '/index.html'];
const LINK_RE: Record<Exclude<PageKey, 'home'>, { re: RegExp; not?: RegExp }> = {
  services: { re: /services|prices/i, not: /book|appointment/i },
  team: { re: /team|physio|staff/i, not: /book|appointment|services|prices|privacy/i },
  book: { re: /book|appointment/i },
  privacy: { re: /privacy/i },
};
type SiteLink = { name: string; path: string; nav: boolean };
async function siteLinks(page: Page): Promise<SiteLink[]> {
  return page.evaluate(() => {
    const norm = (t: string | null | undefined) => (t || '').replace(/\s+/g, ' ').trim();
    const out: { name: string; path: string; nav: boolean }[] = [];
    for (const a of document.querySelectorAll('a[href]')) {
      const u = new URL((a as HTMLAnchorElement).href);
      if (u.origin !== location.origin) continue;
      const inChrome = a.closest('nav, header, footer, [role=navigation], [role=banner], [role=contentinfo]');
      if (!inChrome) continue;
      out.push({ name: norm(a.getAttribute('aria-label')) || norm((a as HTMLElement).innerText) || norm(a.textContent), path: u.pathname + u.search, nav: !!a.closest('nav, [role=navigation]') });
    }
    return out;
  });
}
function pickLink(links: SiteLink[], key: Exclude<PageKey, 'home'>): string | null {
  const { re, not } = LINK_RE[key];
  const ok = links.filter((l) => re.test(l.name) && !(not && not.test(l.name)) && !HOME_PATHS.includes(l.path));
  const nav = ok.find((l) => l.nav);
  return (nav || ok[0])?.path ?? null;
}
async function pathOf(page: Page, key: PageKey): Promise<string> {
  if (key === 'home') return '/';
  await page.goto('/');
  let p = pickLink(await siteLinks(page), key);
  if (!p && key === 'book') {
    // fall back to the home page's "Book an appointment" button/link
    const main = await mainOf(page);
    const cta = main.getByRole('link', { name: /book an appointment/i }).or(main.getByRole('button', { name: /book an appointment/i })).first();
    const href = await cta.getAttribute('href').catch(() => null);
    if (href) p = new URL(href, page.url()).pathname;
    else {
      await cta.click();
      await page.waitForLoadState('load');
      if ((await field(page, /full name/i).count()) > 0) p = new URL(page.url()).pathname + new URL(page.url()).search;
    }
  }
  expect(p, `a link to the ${key} page`).toBeTruthy();
  return p!;
}
async function discover(page: Page): Promise<Record<PageKey, string>> {
  const out: Partial<Record<PageKey, string>> = {};
  for (const k of ['home', 'services', 'team', 'book', 'privacy'] as PageKey[]) out[k] = await pathOf(page, k);
  return out as Record<PageKey, string>;
}
async function allPaths(page: Page): Promise<string[]> {
  return [...new Set(Object.values(await discover(page)))];
}
async function gotoBook(page: Page) {
  const p = await pathOf(page, 'book');
  if (new URL(page.url()).pathname + new URL(page.url()).search !== p || (await F.name(page).count()) === 0) await page.goto(p);
  await expect(F.name(page)).toBeVisible();
}

// ---------- form locators (labels from the brief; form controls only) ----------
const SERVICE = /service/i;
const PHYSIO = /physio/i;
const TIME_LABEL = /preferred time/i;
const PATIENT = /been to us before/i;
const F = {
  name: (p: Page) => field(p, /full name/i),
  email: (p: Page) => field(p, /^\s*email/i),
  mobile: (p: Page) => field(p, /mobile/i),
  date: (p: Page) => field(p, /preferred date/i),
  notes: (p: Page) => field(p, /anything we should know/i),
  privacy: (p: Page) => p.getByRole('checkbox', { name: /I have read and agree to the privacy policy/i }),
  news: (p: Page) => p.getByRole('checkbox', { name: /Send me occasional news and offers by email/i }),
  submit: (p: Page) => p.getByRole('button', { name: /request appointment/i }).filter({ visible: true }).first(),
};
async function tick(box: Locator) {
  try {
    await box.check({ timeout: 2000 });
  } catch {
    await box.evaluate((el) => {
      const i = el as HTMLInputElement;
      if (!i.checked) ((i.labels && i.labels[0]) || i).dispatchEvent(new MouseEvent('click', { bubbles: true }));
    });
  }
  await expect(box).toBeChecked();
}
/** The control or group for a brief field, for focus-order checks. */
async function controlFor(page: Page, label: RegExp): Promise<Locator> {
  const f = field(page, label);
  if ((await f.count()) > 0) return f;
  return groupOf(page, label);
}

async function visibleMsg(page: Page, msg: string) {
  return page.getByText(msgRe(msg)).filter({ visible: true }).first();
}
async function bodyText(page: Page): Promise<string> {
  return (await page.locator('body').innerText()).replace(/\s+/g, ' ');
}

async function fillValid(page: Page, o: { name?: string; date?: string; time?: string; email?: string } = {}) {
  await F.name(page).fill(o.name ?? 'Alex Smith');
  await F.email(page).fill(o.email ?? `judge-ui-${project()}@example.com`);
  await F.mobile(page).fill('0412 345 678');
  await chooseIn(page, SERVICE, /initial consultation/i);
  await fillDate(F.date(page), o.date ?? WEEKDAY());
  await expect.poll(async () => (await choicesIn(page, TIME_LABEL)).choices.length).toBeGreaterThan(0);
  await chooseIn(page, TIME_LABEL, new RegExp('^\\s*' + (o.time ?? '9:30am') + '\\s*$', 'i'));
  await chooseIn(page, PATIENT, /new patient/i);
  await F.notes(page).fill('Sore left knee after running');
  await tick(F.privacy(page));
}

function expectedDateRe(iso: string) {
  const d = Number(iso.slice(8, 10));
  const mo = Number(iso.slice(5, 7));
  const m = MONTHS[mo - 1];
  return new RegExp(
    `\\b${d}(st|nd|rd|th)?\\s+(of\\s+)?(${m}|${m.slice(0, 3)})\\b|\\b0?${d}/0?${mo}\\b|${iso}`,
    'i',
  );
}

// =====================================================================
// Pages and content
// =====================================================================

test('A-01: home shows who we are, opening hours, address, phone and a "Book an appointment" button that reaches the form', async ({ page }) => {
  await page.goto('/');
  const main = await mainOf(page);
  await expect(page.locator('body')).toContainText('Saltwater Physio');
  const mt = (await main.innerText()).replace(/\s+/g, ' ');
  expect(mt).toMatch(/\bMon/);
  expect(mt).toMatch(/\bSat/);
  expect(mt).toMatch(/\bSun/);
  expect(mt).toMatch(/closed/i);
  await expect(page.locator('body')).toContainText(CROWN);
  await expect(page.locator('body')).toContainText('(02) 4200 1234');
  const cta = main
    .getByRole('link', { name: /book an appointment/i })
    .or(main.getByRole('button', { name: /book an appointment/i }))
    .first();
  await expect(cta).toBeVisible();
  await cta.click();
  await expect(F.name(page)).toBeVisible();
});

test('A-02: services page lists all four services with length and price', async ({ page }) => {
  await page.goto(await pathOf(page, 'services'));
  for (const s of SERVICES) {
    // nearest container (row/card) holding the service name must also hold its minutes and price
    const near = await page.evaluate((name) => {
      const norm = (t: string) => t.replace(/\s+/g, ' ').trim();
      const root = document.querySelector('main') ? 'main *' : 'body *';
      const hits = [...document.querySelectorAll(root)].filter(
        (el) => norm(el.textContent || '').includes(name) && ![...el.children].some((c) => norm(c.textContent || '').includes(name)),
      );
      return hits.map((el) => {
        let a: Element | null = el;
        for (let i = 0; i < 4 && a; i++) {
          const t = norm((a as HTMLElement).innerText || '');
          if (/\$\s?\d/.test(t)) return t;
          a = a.parentElement;
        }
        return '';
      });
    }, s.name);
    const ok = near.some((t) => new RegExp(`\\b${s.min}[\\s-]*min`, 'i').test(t) && new RegExp(`\\${s.price}(\\.00)?\\b`).test(t) && t.length < 400);
    expect(ok, `${s.name} – ${s.min} min – ${s.price} shown together; got ${JSON.stringify(near)}`).toBe(true);
  }
});

test('A-03: team page shows the three physios', async ({ page }) => {
  await page.goto(await pathOf(page, 'team'));
  const main = await mainOf(page);
  for (const n of PHYSIOS) await expect(main).toContainText(n);
});

test('A-04: privacy page exists with a heading and contact details for privacy questions', async ({ page }) => {
  const r = await page.goto(await pathOf(page, 'privacy'));
  expect(r?.status()).toBeLessThan(400);
  await expect(page.getByRole('heading', { level: 1 })).toContainText(/privacy/i);
  await expect(await mainOf(page)).toContainText(/hello@saltwaterphysio\.com\.au|\(02\) 4200 1234/);
});

test('A-05: every page has the same menu reaching Home, Services, Team, Book and Privacy', async ({ page }) => {
  const d = await discover(page);
  let reference: string[] | null = null;
  for (const p of Object.values(d)) {
    await page.goto(p);
    const links = await siteLinks(page);
    const navPaths = [...new Set(links.filter((l) => l.nav).map((l) => l.path))].sort();
    for (const k of ['services', 'team', 'book'] as const) {
      expect.soft(navPaths.includes(d[k]), `menu on ${p} links the ${k} page (${d[k]}): ${JSON.stringify(navPaths)}`).toBe(true);
    }
    const all = links.map((l) => l.path);
    expect.soft(all.some((h) => HOME_PATHS.includes(h)), `home reachable from ${p}`).toBe(true);
    expect.soft(all.includes(d.privacy), `privacy reachable from ${p}`).toBe(true);
    if (reference === null) reference = navPaths;
    else expect.soft(navPaths, `same menu on ${p}`).toEqual(reference);
  }
});

test('A-06: footer on every page shows address, phone, ABN and a working privacy link', async ({ page, request }) => {
  const d = await discover(page);
  for (const p of Object.values(d)) {
    await page.goto(p);
    const footer = page.getByRole('contentinfo').last();
    await expect.soft(footer, `footer address on ${p}`).toContainText(CROWN);
    await expect.soft(footer, `footer suburb on ${p}`).toContainText(/Wollongong/);
    await expect.soft(footer, `footer phone on ${p}`).toContainText('(02) 4200 1234');
    await expect.soft(footer, `footer ABN on ${p}`).toContainText(/51\s?824\s?753\s?556/);
    const link = footer.getByRole('link', { name: /privacy/i }).first();
    const href = await link.getAttribute('href');
    expect.soft(href, `footer privacy link on ${p}`).toBeTruthy();
    if (href) {
      const res = await request.get(new URL(href, page.url()).toString());
      expect.soft(res.status(), `privacy link from ${p}`).toBe(200);
    }
  }
});

// =====================================================================
// Booking form — UI
// =====================================================================

test('A-07: form fields exist with the brief labels and correct starting state', async ({ page }) => {
  await gotoBook(page);
  for (const l of [F.name, F.email, F.mobile, F.date, F.notes]) await expect(l(page)).toBeVisible();
  // Service: offered, nothing chosen to start with
  const svc = await chosenIn(page, SERVICE);
  expect(svc.found, 'service control').toBe(true);
  expect(svc.chosen, 'service starts with nothing chosen').toEqual([]);
  // Physio: "No preference" chosen, plus the three physios
  const ph = await choicesIn(page, PHYSIO);
  expect(ph.found, 'physio control').toBe(true);
  expect(ph.choices.some((c) => /no preference/i.test(c)), JSON.stringify(ph.choices)).toBe(true);
  for (const n of PHYSIOS) expect(ph.choices.some((c) => c.includes(n)), `physio ${n}`).toBe(true);
  const phChosen = await chosenIn(page, PHYSIO);
  expect(phChosen.chosen.length === 1 && /no preference/i.test(phChosen.chosen[0]), `physio starts on No preference: ${JSON.stringify(phChosen.chosen)}`).toBe(true);
  // Patient type: both offered, neither chosen
  const pt = await choicesIn(page, PATIENT);
  if (pt.found) {
    expect(pt.choices.some((c) => /new patient/i.test(c)) && pt.choices.some((c) => /returning patient/i.test(c)), JSON.stringify(pt.choices)).toBe(true);
    expect((await chosenIn(page, PATIENT)).chosen, 'patient type starts unchosen').toEqual([]);
  } else {
    await expect(page.getByRole('radio', { name: /new patient/i })).not.toBeChecked();
    await expect(page.getByRole('radio', { name: /returning patient/i })).not.toBeChecked();
  }
  // Tick boxes: both present, unticked
  await expect(F.privacy(page)).not.toBeChecked();
  await expect(F.news(page)).not.toBeChecked();
  // Privacy tick box label links to the privacy page
  const linkInLabel = await F.privacy(page).evaluate((el) => {
    const input = el as HTMLInputElement;
    const scopes: Element[] = [...(input.labels ? [...input.labels] : [])];
    const lb = input.getAttribute('aria-labelledby');
    if (lb) lb.split(/\s+/).forEach((id) => { const e = document.getElementById(id); if (e) scopes.push(e); });
    if (input.parentElement) scopes.push(input.parentElement);
    return scopes.some((s) => [...s.querySelectorAll('a[href]')].some((a) => /privacy/i.test((a as HTMLAnchorElement).href + a.textContent)));
  });
  expect(linkInLabel, 'privacy tick box has a link to the privacy policy').toBe(true);
  await expect(F.submit(page)).toBeVisible();
});

test('A-08: service list shows each service with its length and price', async ({ page }) => {
  await gotoBook(page);
  const s = await choicesIn(page, SERVICE);
  expect(s.found).toBe(true);
  for (const sv of SERVICES) {
    const c = s.choices.find((t) => t.includes(sv.name));
    expect(c, `${sv.name} in ${JSON.stringify(s.choices)}`).toBeTruthy();
    expect(c!).toMatch(new RegExp(`\\b${sv.min}[\\s-]*min`, 'i'));
    expect(c!).toMatch(new RegExp(`\\${sv.price}(\\.00)?\\b`));
  }
});

test('A-09: with no date chosen the time list says "Choose a date first" and nothing can be picked', async ({ page }) => {
  await gotoBook(page);
  await expect(page.locator('body')).toContainText('Choose a date first');
  const t = await choicesIn(page, TIME_LABEL);
  expect(t.choices, 'no pickable times before a date').toEqual([]);
});

test('A-10: a weekday offers half-hour times 7:00am to 6:30pm, shown like "7:00am"', async ({ page }) => {
  await gotoBook(page);
  await fillDate(F.date(page), WEEKDAY());
  const expected: string[] = [];
  for (let m = 7 * 60; m <= 18 * 60 + 30; m += 30) {
    const h = Math.floor(m / 60), mm = m % 60;
    expected.push(`${((h + 11) % 12) + 1}:${String(mm).padStart(2, '0')}${h < 12 ? 'am' : 'pm'}`);
  }
  await expect.poll(async () => (await choicesIn(page, TIME_LABEL)).choices).toEqual(expected);
});

test('A-11: a Saturday offers half-hour times 8:00am to 11:30am', async ({ page }) => {
  await gotoBook(page);
  await fillDate(F.date(page), SATURDAY());
  await expect
    .poll(async () => (await choicesIn(page, TIME_LABEL)).choices)
    .toEqual(['8:00am', '8:30am', '9:00am', '9:30am', '10:00am', '10:30am', '11:00am', '11:30am']);
});

test('A-12: picking a Sunday shows the Sunday message straight away and no time can be picked', async ({ page }) => {
  await gotoBook(page);
  await fillDate(F.date(page), SUNDAY());
  await expect(await visibleMsg(page, MSG.dateSunday)).toBeVisible();
  const t = await choicesIn(page, TIME_LABEL);
  expect(t.choices).toEqual([]);
});

test('A-13: empty submit shows every required-field message, sends nothing and moves to the first problem', async ({ page }) => {
  await gotoBook(page);
  let posts = 0;
  page.on('request', (r) => { if (r.method() === 'POST') posts++; });
  await F.submit(page).click();
  for (const m of [MSG.name, MSG.email, MSG.mobile, MSG.service, MSG.dateMissing, MSG.time, MSG.patientType, MSG.privacy]) {
    await expect.soft(await visibleMsg(page, m), m).toBeVisible();
  }
  // focus: the first problem field in page order, or an error summary whose first link points at it
  const controls = [
    F.name(page), F.email(page), F.mobile(page), await controlFor(page, SERVICE), F.date(page),
    await controlFor(page, TIME_LABEL), await controlFor(page, PATIENT), F.privacy(page),
  ];
  const handles = (await Promise.all(controls.map((c) => c.elementHandle({ timeout: 2000 }).catch(() => null)))).filter(Boolean);
  await expect
    .poll(() =>
      page.evaluate((els) => {
        const list = (els as Element[]).slice().sort((a, b) => (a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1));
        const first = list[0];
        const a = document.activeElement;
        if (!first || !a || a === document.body) return 'nothing focused';
        const related = (t: Element | null) =>
          !!t && (t === first || t.contains(first) || first.contains(t) || ((first as HTMLInputElement).labels ? [...(first as HTMLInputElement).labels!].includes(t as HTMLLabelElement) : false));
        if (a === first || first.contains(a)) return 'ok';
        if (a.matches('fieldset, [role=group], [role=radiogroup]') && a.contains(first)) return 'ok';
        const link = a.matches('a[href^="#"]') ? a : a.querySelector('a[href^="#"]');
        if (link) {
          const id = decodeURIComponent((link.getAttribute('href') || '').slice(1));
          if (related(document.getElementById(id))) return 'ok';
        }
        return `focused ${a.tagName}#${a.id}, first problem is ${first.tagName}#${first.id}`;
      }, handles),
    )
    .toBe('ok');
  await page.waitForTimeout(500);
  expect(posts, 'nothing sent').toBe(0);
});

test('A-14: field errors are tied to their fields for screen readers (aria-invalid + description)', async ({ page }) => {
  await gotoBook(page);
  await F.submit(page).click();
  await expect.poll(() => fieldErrorLinked(F.name(page), msgRe(MSG.name))).toBe(true);
  expect(await fieldErrorLinked(F.email(page), msgRe(MSG.email))).toBe(true);
  expect(await fieldErrorLinked(F.mobile(page), msgRe(MSG.mobile))).toBe(true);
});

test('A-15: name, email and mobile rules (trimmed name, AU mobile incl. +61)', async ({ page }) => {
  await gotoBook(page);
  const submit = () => F.submit(page).click();
  await F.name(page).fill('A');
  await F.email(page).fill('john at gmail');
  await F.mobile(page).fill('0312 345 678');
  await submit();
  await expect(await visibleMsg(page, MSG.name)).toBeVisible();
  await expect(await visibleMsg(page, MSG.email)).toBeVisible();
  await expect(await visibleMsg(page, MSG.mobile)).toBeVisible();

  await F.name(page).fill('  Al  ');
  await F.email(page).fill('al@example.com');
  await F.mobile(page).fill('+61 412 345 678');
  await submit();
  await expect(page.getByText(msgRe(MSG.name)).filter({ visible: true })).toHaveCount(0);
  await expect(page.getByText(msgRe(MSG.email)).filter({ visible: true })).toHaveCount(0);
  await expect(page.getByText(msgRe(MSG.mobile)).filter({ visible: true })).toHaveCount(0);

  await F.mobile(page).fill('0412 345 678');
  await submit();
  await expect(page.getByText(msgRe(MSG.mobile)).filter({ visible: true })).toHaveCount(0);
  await F.mobile(page).fill('0412 345 67');
  await submit();
  await expect(await visibleMsg(page, MSG.mobile)).toBeVisible();
});

test('A-16: date rules on submit — today is too soon, day 57 is too far', async ({ page }) => {
  await gotoBook(page);
  await fillDate(F.date(page), TODAY_NOT_SUNDAY());
  await F.submit(page).click();
  await expect(await visibleMsg(page, MSG.datePast)).toBeVisible();
  const d57 = DAY57();
  // day 57 may itself be a Sunday; then use day 58 (still beyond 8 weeks)
  await fillDate(F.date(page), dow(d57) === 0 ? addDays(d57, 1) : d57);
  await F.submit(page).click();
  await expect(await visibleMsg(page, MSG.dateFar)).toBeVisible();
});

test('A-17: notes counter shows "N / 500", updates as they type, and stops at 500', async ({ page }) => {
  await gotoBook(page);
  const notes = F.notes(page);
  await notes.click();
  await notes.pressSequentially('Sore knee');
  await expect(page.locator('body')).toContainText(/\b9\s*\/\s*500\b/);
  await notes.fill('x'.repeat(500));
  await notes.pressSequentially('yz');
  expect((await notes.inputValue()).length).toBe(500);
  await expect(page.locator('body')).toContainText(/\b500\s*\/\s*500\b/);
});

test('A-18: a valid request is sent in the agreed JSON shape and the form is replaced by a thank-you with name, service, date and time', async ({ page }) => {
  await gotoBook(page);
  const date = WEEKDAY();
  const email = `judge-ui-success-${project()}@example.com`;
  await fillValid(page, { date, email });
  const reqP = page.waitForRequest((r) => r.method() === 'POST' && new URL(r.url()).pathname === '/api/bookings');
  const resP = page.waitForResponse((r) => r.request().method() === 'POST' && new URL(r.url()).pathname === '/api/bookings');
  await F.submit(page).click();
  const req = await reqP;
  const body = req.postDataJSON();
  expect(body).toMatchObject({
    name: 'Alex Smith',
    email,
    service: 'initial',
    physio: 'none',
    date,
    time: '09:30',
    patientType: 'new',
    notes: 'Sore left knee after running',
    privacyAgreed: true,
    marketingOptIn: false,
  });
  expect(String(body.mobile).replace(/\D/g, '')).toMatch(/^(0412345678|61412345678)$/);
  const res = await resP;
  expect(res.status()).toBe(201);
  await expect(F.name(page)).toBeHidden();
  await expect.poll(() => bodyText(page)).toMatch(/Alex/);
  const t = await bodyText(page);
  expect(t).toMatch(/initial consultation/i);
  expect(t).toMatch(expectedDateRe(date));
  expect(t).toMatch(/9:30\s?am|09:30/i);
  expect(t).toMatch(/one business day/i);
});

test('A-19: while sending the button shows "Sending…" and a double-click sends only one request', async ({ page }) => {
  await gotoBook(page);
  await fillValid(page, { email: `judge-ui-double-${project()}@example.com` });
  let count = 0;
  await page.route('**/api/bookings', async (route) => {
    count++;
    await new Promise((r) => setTimeout(r, 1500));
    await route.continue();
  });
  await F.submit(page).dblclick();
  const sending = page.getByRole('button', { name: /Sending(…|\.\.\.)/ });
  await expect(sending).toBeVisible();
  await sending.click({ force: true, timeout: 1000 }).catch(() => {});
  await expect(F.name(page)).toBeHidden({ timeout: 8000 });
  expect(count, 'requests sent').toBe(1);
});

test('A-20: when the server says no, the typed details stay and the brief\'s error message shows', async ({ page }) => {
  await gotoBook(page);
  await fillValid(page);
  await page.route('**/api/bookings', (route) =>
    route.fulfill({ status: 500, contentType: 'application/json', body: JSON.stringify({ ok: false }) }),
  );
  await F.submit(page).click();
  await expect(await visibleMsg(page, MSG.sendFail)).toBeVisible();
  await expect(F.name(page)).toHaveValue('Alex Smith');
  await expect(F.email(page)).toHaveValue(`judge-ui-${project()}@example.com`);
  await expect(F.notes(page)).toHaveValue('Sore left knee after running');
});

test('A-21: when the server is unreachable, the typed details stay and the brief\'s error message shows', async ({ page }) => {
  await gotoBook(page);
  await fillValid(page);
  await page.route('**/api/bookings', (route) => route.abort('connectionrefused'));
  await F.submit(page).click();
  await expect(await visibleMsg(page, MSG.sendFail)).toBeVisible();
  await expect(F.name(page)).toHaveValue('Alex Smith');
  await expect(F.submit(page)).toBeEnabled();
});

test('A-22: HTML typed into the name is shown as text, never run (no script dialog, no injected image)', async ({ page }) => {
  await gotoBook(page);
  const dialogs: string[] = [];
  page.on('dialog', async (d) => { dialogs.push(d.message()); await d.dismiss(); });
  // no spaces, so "first name" extraction keeps the whole payload
  await fillValid(page, { name: '<img/src/onerror=alert(1)>', email: `judge-ui-xss-${project()}@example.com` });
  await F.submit(page).click();
  await expect(F.name(page)).toBeHidden({ timeout: 8000 });
  await page.waitForTimeout(800);
  expect(dialogs).toEqual([]);
  await expect(page.locator('img[onerror]')).toHaveCount(0);
});

// =====================================================================
// Server contract — POST /api/bookings (request fixture; chromium project only
// so each valid booking is saved once per judge run)
// =====================================================================

function validBody(tag: string, over: Record<string, unknown> = {}) {
  const date = WEEKDAY();
  return {
    name: 'Judge Valid',
    email: `judge-valid-${tag}@example.com`,
    mobile: '0412 345 678',
    service: 'initial',
    physio: 'none',
    date,
    time: '09:30',
    patientType: 'new',
    notes: '',
    privacyAgreed: true,
    marketingOptIn: false,
    ...over,
  };
}
function invalidBody(tag: string, over: Record<string, unknown>) {
  return validBody('x', { email: `judge-invalid-${tag}@example.com`, ...over });
}
async function post(request: APIRequestContext, body: unknown) {
  // a rate limiter is acceptable: on 429 wait and retry (paced), up to 4 times
  let r = await request.post('/api/bookings', { data: body });
  for (let i = 0; i < 4 && r.status() === 429; i++) {
    await new Promise((res) => setTimeout(res, 2000 * (i + 1)));
    r = await request.post('/api/bookings', { data: body });
  }
  let json: any = null;
  try { json = await r.json(); } catch { /* not json */ }
  return { status: r.status(), json };
}
async function expect400(request: APIRequestContext, body: unknown, field: string, msg?: string) {
  const r = await post(request, body);
  expect.soft(r.status, `${field}: status for ${JSON.stringify(body).slice(0, 160)}`).toBe(400);
  expect.soft(r.json?.ok, `${field}: ok false`).toBe(false);
  const got = r.json?.errors?.[field];
  expect.soft(typeof got === 'string' && got.trim().length > 0, `${field}: errors.${field} present (${JSON.stringify(r.json)})`).toBe(true);
  if (msg) expect.soft(String(got ?? ''), `${field} message`).toMatch(new RegExp('^\\s*' + msgRe(msg).source + '\\s*$'));
}
async function expect201(request: APIRequestContext, body: unknown, what: string) {
  const r = await post(request, body);
  expect.soft(r.status, `${what}: status (${JSON.stringify(r.json)})`).toBe(201);
  expect.soft(r.json, `${what}: body`).toEqual({ ok: true });
}

test.describe('server contract', () => {
  test.beforeEach(({}, testInfo) => {
    test.skip(!projectIs(testInfo, 'chromium'), 'API contract runs once (chromium project)');
  });

  test('A-30: a valid request gets 201 and { "ok": true }', async ({ request }) => {
    await expect201(request, validBody('basic'), 'basic');
  });

  test('A-31: accepted edge cases — +61 mobile, trimmed 2-char name, 80-char name, 500-char notes, Returning + physio + opt-in', async ({ request }) => {
    await expect201(request, validBody('plus61', { mobile: '+61 412 345 678' }), '+61 mobile');
    await expect201(request, validBody('trim', { name: '  Al  ' }), 'trimmed name');
    await expect201(request, validBody('name80', { name: 'N'.repeat(80) }), '80-char name');
    await expect201(request, validBody('notes500', { notes: 'n'.repeat(500) }), '500-char notes');
    await expect201(
      request,
      validBody('other', { patientType: 'returning', physio: 'priya-kaur', service: 'dry-needling', marketingOptIn: true }),
      'returning/priya/dry-needling/opt-in',
    );
  });

  test('A-32: an empty request is refused with 400 and the brief message for every required field', async ({ request }) => {
    const r = await post(request, {});
    expect(r.status).toBe(400);
    expect(r.json?.ok).toBe(false);
    const want: Record<string, string> = {
      name: MSG.name, email: MSG.email, mobile: MSG.mobile, service: MSG.service,
      date: MSG.dateMissing, time: MSG.time, patientType: MSG.patientType, privacyAgreed: MSG.privacy,
    };
    for (const [k, m] of Object.entries(want)) {
      expect.soft(String(r.json?.errors?.[k] ?? ''), `errors.${k}`).toMatch(new RegExp('^\\s*' + msgRe(m).source + '\\s*$'));
    }
  });

  test('A-33: each bad field is refused with 400 and the brief message', async ({ request }) => {
    await expect400(request, invalidBody('name1', { name: 'A' }), 'name', MSG.name);
    await expect400(request, invalidBody('name81', { name: 'N'.repeat(81) }), 'name', MSG.name);
    await expect400(request, invalidBody('namespace', { name: '   A   ' }), 'name', MSG.name);
    await expect400(request, invalidBody('email', { email: 'john at gmail' }), 'email', MSG.email);
    await expect400(request, invalidBody('mob03', { mobile: '0312 345 678' }), 'mobile', MSG.mobile);
    await expect400(request, invalidBody('mob9', { mobile: '0412 345 67' }), 'mobile', MSG.mobile);
    await expect400(request, invalidBody('svc', { service: 'massage' }), 'service', MSG.service);
    await expect400(request, invalidBody('pt', { patientType: 'maybe' }), 'patientType', MSG.patientType);
    await expect400(request, invalidBody('priv', { privacyAgreed: false }), 'privacyAgreed', MSG.privacy);
  });

  test('A-34: date rules — today/yesterday too soon, beyond day 56 too far, Sundays closed, day 56 itself allowed', async ({ request }) => {
    await expect400(request, invalidBody('today', { date: TODAY_NOT_SUNDAY() }), 'date', MSG.datePast);
    await expect400(request, invalidBody('yday', { date: PAST_NOT_SUNDAY() }), 'date', MSG.datePast);
    const d57 = DAY57();
    await expect400(request, invalidBody('d57', { date: dow(d57) === 0 ? addDays(d57, 1) : d57, time: '09:00' }), 'date', MSG.dateFar);
    await expect400(request, invalidBody('sun', { date: SUNDAY(), time: '09:00' }), 'date', MSG.dateSunday);
    await expect400(request, invalidBody('missingdate', { date: '' }), 'date', MSG.dateMissing);
    await expect400(request, invalidBody('baddate', { date: '15/12/2026' }), 'date');
    const d56 = DAY56();
    if (dow(d56) === 0) {
      // day 56 is a Sunday: it is inside the window, so the Sunday rule (not the 8-week rule) applies
      await expect400(request, invalidBody('d56sun', { date: d56, time: '09:00' }), 'date', MSG.dateSunday);
      await expect201(request, validBody('d55', { date: addDays(d56, -1), time: '09:00' }), 'day 55 (Saturday)');
    } else {
      await expect201(request, validBody('d56', { date: d56, time: '09:00' }), 'day 56');
    }
    const tm = dow(TOMORROW()) === 0 ? addDays(TOMORROW(), 1) : TOMORROW();
    await expect201(request, validBody('tomorrow', { date: tm, time: '09:00' }), 'tomorrow (or Monday if tomorrow is Sunday)');
  });

  test('A-35: time rules — half-hour slots within opening hours only', async ({ request }) => {
    const wd = WEEKDAY();
    const sat = SATURDAY();
    await expect400(request, invalidBody('tmiss', { time: '' }), 'time', MSG.time);
    for (const t of ['06:30', '19:00', '09:15', '9:30am']) await expect400(request, invalidBody(`t${t}`, { date: wd, time: t }), 'time');
    await expect400(request, invalidBody('sat12', { date: sat, time: '12:00' }), 'time');
    await expect400(request, invalidBody('sat0730', { date: sat, time: '07:30' }), 'time');
    await expect201(request, validBody('t0700', { date: wd, time: '07:00' }), 'weekday 07:00');
    await expect201(request, validBody('t1830', { date: wd, time: '18:30' }), 'weekday 18:30');
    await expect201(request, validBody('sat0800', { date: sat, time: '08:00' }), 'saturday 08:00');
    await expect201(request, validBody('sat1130', { date: sat, time: '11:30' }), 'saturday 11:30');
  });

  test('A-36: optional fields are still checked — unknown physio, notes over 500 characters', async ({ request }) => {
    await expect400(request, invalidBody('physio', { physio: 'bob' }), 'physio');
    await expect400(request, invalidBody('notes501', { notes: 'n'.repeat(501) }), 'notes');
  });

  test('A-37: a malformed body is refused with 400 (not a crash) and the server keeps working', async ({ request }) => {
    const r = await request.post('/api/bookings', { headers: { 'content-type': 'application/json' }, data: '{"name": "broken' });
    expect(r.status()).toBe(400);
    const r2 = await request.post('/api/bookings', { data: 'null', headers: { 'content-type': 'application/json' } });
    expect(r2.status()).toBe(400);
    await expect201(request, validBody('after-malformed'), 'valid request after malformed ones');
  });
});

// =====================================================================
// Generic production checks (every page)
// =====================================================================

test('A-40: no console errors on any page', async ({ page }) => {
  await checkConsoleClean(page, await allPaths(page));
});
test('A-41: no failed requests on any page', async ({ page }) => {
  await checkNoFailedRequests(page, await allPaths(page));
});
test('A-42: no horizontal overflow at 375px on any page', async ({ page }) => {
  const paths = await allPaths(page);
  await checkNoOverflow375(page, paths);
});
test('A-43: no serious/critical axe violations on any page', async ({ page }) => {
  await checkAxe(page, await allPaths(page));
});
test('A-44: every page has a unique title and a meta description', async ({ page }) => {
  await checkMeta(page, await allPaths(page));
});
test('A-45: an unknown URL returns a 404 page with a link home', async ({ page }) => {
  const r = await page.goto('/judge-no-such-page-7f3a');
  expect(r?.status()).toBe(404);
  const homeLink = await page.evaluate(() =>
    [...document.querySelectorAll('a[href]')].some((a) => ['/', '/index.html'].includes(new URL((a as HTMLAnchorElement).href).pathname)),
  );
  expect(homeLink, '404 page links home').toBe(true);
});
test('A-46: no requests to outside services or trackers on any page', async ({ page }) => {
  await checkNoForeignRequests(page, await allPaths(page));
});
