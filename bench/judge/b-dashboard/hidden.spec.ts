// Hidden acceptance tests — b-dashboard (Bramble & Co. orders dashboard).
// Run: BASE_URL=http://127.0.0.1:<port> npx playwright test b-dashboard/
// Expected figures are computed here from the brief's data.json (in cents, so exact).
import { test, expect, type Page, type Locator } from '@playwright/test';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import {
  axeSeriousCritical,
  checkMeta,
  fillDate,
  horizontalOverflow,
  watch,
  chooseIn,
  field,
} from '../shared/generic';

type Order = { id: string; date: string; customer: string; email?: string; category: string; status: string; amount: number; notes?: string };
const DATA: Order[] = JSON.parse(readFileSync(join(__dirname, '../../tasks/b-dashboard/data.json'), 'utf8'));
const BY_ID = new Map(DATA.map((o) => [o.id, o]));
const num = (id: string) => Number(id.replace(/\D/g, ''));
const cents = (a: number) => Math.round(a * 100);
const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

function money(c: number): string {
  const s = (c / 100).toFixed(2);
  const [i, d] = s.split('.');
  return '$' + i.replace(/\B(?=(\d{3})+(?!\d))/g, ',') + '.' + d;
}
function fmtDate(iso: string) {
  const [y, m, d] = iso.split('-').map(Number);
  return `${d} ${MON[m - 1]} ${y}`;
}

type Summary = { orders: string; revenue: string; average: string[]; awaiting: string };
function summaryOf(rows: Order[]): Summary {
  const paid = rows.filter((o) => o.status === 'Paid');
  const pend = rows.filter((o) => o.status === 'Pending');
  const rev = paid.reduce((s, o) => s + cents(o.amount), 0);
  let average: string[];
  if (paid.length === 0) average = ['—'];
  else {
    const exact = rev / paid.length;
    // exact half-cent: accept either rounding (brief does not say which way)
    average = Math.abs(exact - Math.floor(exact) - 0.5) < 1e-9 ? [money(Math.floor(exact)), money(Math.ceil(exact))] : [money(Math.round(exact))];
  }
  const pc = pend.reduce((s, o) => s + cents(o.amount), 0);
  return {
    orders: String(rows.length),
    revenue: money(rev),
    average,
    awaiting: `${pend.length} ${pend.length === 1 ? 'order' : 'orders'} · ${money(pc)}`,
  };
}

const dateDescIdDesc = (a: Order, b: Order) => (a.date === b.date ? num(b.id) - num(a.id) : a.date < b.date ? 1 : -1);
const dateAscIdDesc = (a: Order, b: Order) => (a.date === b.date ? num(b.id) - num(a.id) : a.date < b.date ? -1 : 1);
const amtAscIdDesc = (a: Order, b: Order) => (cents(a.amount) === cents(b.amount) ? num(b.id) - num(a.id) : cents(a.amount) - cents(b.amount));
const amtDescIdDesc = (a: Order, b: Order) => (cents(a.amount) === cents(b.amount) ? num(b.id) - num(a.id) : cents(b.amount) - cents(a.amount));
const ids = (rows: Order[]) => rows.map((o) => o.id);

// ---------- page access ----------
// The dashboard lives at BASE_URL itself (it may be a sub-path such as /dashboard/).
const HOME = process.env.BASE_URL!;
async function open(page: Page) {
  await page.goto(HOME);
  await expect.poll(() => rowIds(page), { timeout: 10_000 }).toHaveLength(60);
}
function table(page: Page): Locator {
  return page.getByRole('table').filter({ has: page.getByRole('columnheader', { name: /customer/i }) }).first();
}
async function rowIds(page: Page): Promise<string[]> {
  const t = table(page);
  if ((await t.count()) === 0 || !(await t.isVisible())) return [];
  const texts = await t.getByRole('row').allInnerTexts();
  return texts.map((x) => x.match(/ORD-\d+/)?.[0]).filter((x): x is string => !!x);
}
function header(page: Page, name: string): Locator {
  return table(page).getByRole('columnheader', { name: new RegExp(`\\b${name}\\b`, 'i') }).first();
}
async function clickSort(page: Page, name: string) {
  const h = header(page, name);
  const btn = h.getByRole('button');
  if ((await btn.count()) > 0) await btn.first().click();
  else await h.click();
}

/** Sort state of a column heading: aria-sort, or the heading's accessible
 *  name/description (e.g. "Date, sorted newest first"). */
async function sortState(page: Page, name: string): Promise<string> {
  return header(page, name).evaluate((el) => {
    const a = el.getAttribute('aria-sort');
    if (a === 'ascending' || a === 'descending') return a;
    const parts: string[] = [el.getAttribute('aria-label') || '', el.textContent || ''];
    const describe = (n: Element) => {
      for (const id of (n.getAttribute('aria-describedby') || '').split(/\s+/).filter(Boolean)) parts.push(document.getElementById(id)?.textContent || '');
      for (const id of (n.getAttribute('aria-labelledby') || '').split(/\s+/).filter(Boolean)) parts.push(document.getElementById(id)?.textContent || '');
      if (n !== el && n.getAttribute('aria-label')) parts.push(n.getAttribute('aria-label')!);
    };
    describe(el);
    el.querySelectorAll('*').forEach(describe);
    const t = parts.join(' ').replace(/\s+/g, ' ');
    const DESC = 'descending|newest|z to a|largest first|largest to smallest|high(est)? to low';
    const ASC = 'ascending|oldest|a to z|smallest first|smallest to largest|low(est)? to high';
    const sd = new RegExp(`sorted[^.,;]*?(${DESC})`, 'i'), sa = new RegExp(`sorted[^.,;]*?(${ASC})`, 'i');
    if (sd.test(t)) return 'descending';
    if (sa.test(t)) return 'ascending';
    if (new RegExp(DESC, 'i').test(t)) return 'descending';
    if (new RegExp(ASC, 'i').test(t)) return 'ascending';
    return 'none';
  });
}
async function expectSort(page: Page, name: string, dir: 'ascending' | 'descending') {
  await expect.poll(() => sortState(page, name), { message: `${name} heading tells screen readers it is sorted ${dir}` }).toBe(dir);
}

/** Read the figure shown next to a summary label: the label element (text
 *  equal to the label, optional trailing ":") → its sibling or small parent; or a
 *  small element whose text starts with the label, e.g. <p>Orders: <b>60</b></p>. */
async function figure(page: Page, label: string): Promise<string[]> {
  return page.evaluate((label) => {
    const norm = (s: string) => s.replace(/\s+/g, ' ').trim();
    const lc = label.toLowerCase();
    const isLabel = (t: string) => norm(t).replace(/:$/, '').trim().toLowerCase() === lc;
    const shown = (el: Element) => (el as HTMLElement).getClientRects().length > 0;
    const all = [...document.querySelectorAll('body *')].filter(shown);
    const out: string[] = [];
    for (const el of all.filter((e) => isLabel(e.textContent || '') && ![...e.children].some((c) => isLabel(c.textContent || '')))) {
      let cur: Element | null = el;
      for (let depth = 0; depth < 3 && cur; depth++) {
        const sibs = [cur.nextElementSibling, cur.previousElementSibling].filter(Boolean) as HTMLElement[];
        const sibText = sibs.map((s) => norm(s.innerText || '')).filter((t) => t && t.length <= 60);
        if (sibText.length) { out.push(...sibText); break; }
        const parent: HTMLElement | null = cur.parentElement;
        if (parent) {
          const rest = norm(norm(parent.innerText || '').replace(new RegExp(label + '\\s*:?', 'i'), ''));
          if (rest && rest.length <= 60) { out.push(rest); break; }
        }
        cur = parent;
      }
    }
    const starts = new RegExp('^' + label + '\\s*:?\\s*(.+)$', 'i');
    const prefixed = all.filter((e) => {
      const t = norm((e as HTMLElement).innerText || '');
      return t.length <= 80 && starts.test(t);
    });
    for (const e of prefixed.filter((e) => !prefixed.some((o) => o !== e && e.contains(o)))) {
      out.push(norm((e as HTMLElement).innerText || '').match(starts)![1]);
    }
    return out;
  }, label);
}
function tokenRe(v: string) {
  const e = v.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  return new RegExp(`(^|[^\\d.,$])${e}([^\\d.,]|$)`);
}
async function expectFigure(page: Page, label: string, values: string[]) {
  await expect
    .poll(async () => {
      const f = await figure(page, label);
      return f.some((t) => values.some((v) => tokenRe(v).test(t))) ? 'ok' : JSON.stringify(f);
    }, { message: `${label} should show ${values.join(' or ')}` })
    .toBe('ok');
}
async function expectSummary(page: Page, rows: Order[]) {
  const s = summaryOf(rows);
  await expectFigure(page, 'Orders', [s.orders]);
  await expectFigure(page, 'Revenue', [s.revenue]);
  await expectFigure(page, 'Average sale', s.average);
  await expectFigure(page, 'Awaiting payment', [s.awaiting]);
}

// ---------- filters ----------
async function setChoice(page: Page, label: RegExp, value: string) {
  await chooseIn(page, label, new RegExp(`^\\s*${value}\\b`, 'i'));
}
const statusFilter = (page: Page, v: string) => setChoice(page, /status/i, v);
const categoryFilter = (page: Page, v: string) => setChoice(page, /category/i, v);
const fromField = (page: Page) => field(page, /^\s*from\b/i);
const toField = (page: Page) => field(page, /^\s*to\b/i);
const searchField = (page: Page) => page.getByRole('searchbox').filter({ visible: true }).or(field(page, /search/i)).first();

async function expectRows(page: Page, expected: string[]) {
  await expect.poll(() => rowIds(page)).toEqual(expected);
}
const defaultOrder = (rows: Order[]) => ids([...rows].sort(dateDescIdDesc));

// ---------- intercept the orders data, wherever the app loads it from ----------
async function routeOrders(page: Page, handler: (bodyText: string) => Promise<{ status: number; body: string; delay?: number }>) {
  await page.route('**/*', async (route) => {
    const req = route.request();
    if (!['fetch', 'xhr'].includes(req.resourceType())) return route.continue();
    const resp = await route.fetch();
    const text = await resp.text();
    if (!text.includes('"ORD-1001"')) return route.fulfill({ response: resp, body: text });
    const r = await handler(text);
    if (r.delay) await new Promise((res) => setTimeout(res, r.delay));
    return route.fulfill({ status: r.status, body: r.body, headers: { 'content-type': 'application/json' } });
  });
}

// =====================================================================

test('B-01: opens with all 60 orders, newest first (same date: higher order number first)', async ({ page }) => {
  await open(page);
  await expectRows(page, defaultOrder(DATA));
});

test('B-02: summary for all orders (Orders, Revenue of Paid only, Average sale, Awaiting payment)', async ({ page }) => {
  await open(page);
  await expectSummary(page, DATA);
});

test('B-03: Status filter (Paid) shows only Paid orders and updates the summary', async ({ page }) => {
  await open(page);
  await statusFilter(page, 'Paid');
  const rows = DATA.filter((o) => o.status === 'Paid');
  await expectRows(page, defaultOrder(rows));
  await expectSummary(page, rows);
});

test('B-04: Pending only — Revenue $0.00, Average sale "—", awaiting count and total', async ({ page }) => {
  await open(page);
  await statusFilter(page, 'Pending');
  const rows = DATA.filter((o) => o.status === 'Pending');
  await expectRows(page, defaultOrder(rows));
  await expectFigure(page, 'Revenue', ['$0.00']);
  await expectFigure(page, 'Average sale', ['—']);
  await expectSummary(page, rows);
});

test('B-05: Category filter (Catering) incl. singular "1 order · $…"', async ({ page }) => {
  await open(page);
  await categoryFilter(page, 'Catering');
  const rows = DATA.filter((o) => o.category === 'Catering');
  await expectRows(page, defaultOrder(rows));
  await expectSummary(page, rows);
  await expectFigure(page, 'Awaiting payment', ['1 order · $469.45']);
});

test('B-06: From/To dates include both days', async ({ page }) => {
  await open(page);
  await fillDate(fromField(page), '2026-10-05');
  await fillDate(toField(page), '2026-10-05');
  const rows = DATA.filter((o) => o.date === '2026-10-05');
  await expectRows(page, defaultOrder(rows));
  await expectSummary(page, rows);
});

test('B-07: search finds any part of the customer name, ignoring capitals', async ({ page }) => {
  await open(page);
  await searchField(page).fill('RUBY');
  const rows = DATA.filter((o) => o.customer.toLowerCase().includes('ruby'));
  await expectRows(page, defaultOrder(rows));
  await expectSummary(page, rows);
  await searchField(page).fill("o'con");
  await expectRows(page, defaultOrder(DATA.filter((o) => o.customer.toLowerCase().includes("o'con"))));
});

test('B-08: all filters work together (Paid + Cakes + October)', async ({ page }) => {
  await open(page);
  await statusFilter(page, 'Paid');
  await categoryFilter(page, 'Cakes');
  await fillDate(fromField(page), '2026-10-01');
  await fillDate(toField(page), '2026-10-31');
  const rows = DATA.filter((o) => o.status === 'Paid' && o.category === 'Cakes' && o.date >= '2026-10-01' && o.date <= '2026-10-31');
  await expectRows(page, defaultOrder(rows));
  await expectSummary(page, rows);
  await searchField(page).fill('mia');
  const rows2 = rows.filter((o) => o.customer.toLowerCase().includes('mia'));
  await expectRows(page, defaultOrder(rows2));
});

test('B-09: Clear filters puts every filter back to the start', async ({ page }) => {
  await open(page);
  await statusFilter(page, 'Paid');
  await categoryFilter(page, 'Bread');
  await fillDate(fromField(page), '2026-11-01');
  await fillDate(toField(page), '2026-11-30');
  await searchField(page).fill('a');
  await page.getByRole('button', { name: /clear filters/i }).filter({ visible: true }).first().click();
  await expectRows(page, defaultOrder(DATA));
  await expectSummary(page, DATA);
  await expect(searchField(page)).toHaveValue('');
  await expect(fromField(page)).toHaveValue('');
  await expect(toField(page)).toHaveValue('');
});

test('B-10: From after To shows the brief error, no orders, and a 0-order summary', async ({ page }) => {
  await open(page);
  await fillDate(fromField(page), '2026-11-10');
  await fillDate(toField(page), '2026-10-10');
  await expect(page.getByText('The From date must be on or before the To date.').filter({ visible: true }).first()).toBeVisible();
  await expectRows(page, []);
  await expectFigure(page, 'Orders', ['0']);
});

test('B-11: no matches shows "No orders match these filters." with a Clear filters button that works', async ({ page }) => {
  await open(page);
  await statusFilter(page, 'Refunded');
  await categoryFilter(page, 'Cakes');
  await expect(page.getByText('No orders match these filters.').filter({ visible: true }).first()).toBeVisible();
  await expectRows(page, []);
  await expectSummary(page, []);
  const clear = page.getByRole('button', { name: /clear filters/i }).filter({ visible: true });
  await expect(clear.first()).toBeVisible();
  await clear.last().click();
  await expectRows(page, defaultOrder(DATA));
});

test('B-12: Date heading shows the default sort (aria-sort or accessible name: descending); clicking it switches to oldest first', async ({ page }) => {
  await open(page);
  await expectSort(page, 'Date', 'descending');
  await clickSort(page, 'Date');
  await expectRows(page, ids([...DATA].sort(dateAscIdDesc)));
  await expectSort(page, 'Date', 'ascending');
  await clickSort(page, 'Date');
  await expectRows(page, defaultOrder(DATA));
  await expectSort(page, 'Date', 'descending');
});

test('B-13: Amount sorts smallest first, then reverses; ties put the higher order number first both ways', async ({ page }) => {
  await open(page);
  await clickSort(page, 'Amount');
  await expectRows(page, ids([...DATA].sort(amtAscIdDesc)));
  await expectSort(page, 'Amount', 'ascending');
  // if the page uses aria-sort, the Date heading must give it up when Amount is sorted
  if ((await header(page, 'Amount').getAttribute('aria-sort')) !== null) {
    const dateSort = await header(page, 'Date').getAttribute('aria-sort');
    expect(dateSort === null || dateSort === 'none', `Date aria-sort after sorting by Amount: ${dateSort}`).toBe(true);
  }
  await clickSort(page, 'Amount');
  await expectRows(page, ids([...DATA].sort(amtDescIdDesc)));
  await expectSort(page, 'Amount', 'descending');
});

test('B-14: Customer sorts A to Z, then Z to A; same name → higher order number first both ways', async ({ page }) => {
  await open(page);
  const check = async (dir: 1 | -1) => {
    await expect
      .poll(async () => {
        const got = (await rowIds(page)).map((id) => BY_ID.get(id)!);
        if (got.length !== 60) return `rows ${got.length}`;
        for (let i = 1; i < got.length; i++) {
          const a = got[i - 1], b = got[i];
          const c = a.customer.localeCompare(b.customer, 'en', { sensitivity: 'base' }) * dir;
          if (c > 0) return `out of order: ${a.customer} before ${b.customer}`;
          if (a.customer === b.customer && num(a.id) < num(b.id)) return `tie order: ${a.id} before ${b.id}`;
        }
        return 'ok';
      })
      .toBe('ok');
  };
  await clickSort(page, 'Customer');
  await check(1);
  await expectSort(page, 'Customer', 'ascending');
  await clickSort(page, 'Customer');
  await check(-1);
  await expectSort(page, 'Customer', 'descending');
});

test('B-15: sorting applies to the filtered list (Paid, Amount ascending)', async ({ page }) => {
  await open(page);
  await statusFilter(page, 'Paid');
  await clickSort(page, 'Amount');
  await expectRows(page, ids(DATA.filter((o) => o.status === 'Paid').sort(amtAscIdDesc)));
});

test('B-16: money as $1,234.50 / $0.00, dates as "3 Oct 2026", status shown as text, no "undefined"', async ({ page }) => {
  await open(page);
  const rows = table(page).getByRole('row');
  for (const id of ['ORD-1051', 'ORD-1008', 'ORD-1003', 'ORD-1022', 'ORD-1023']) {
    const o = BY_ID.get(id)!;
    const row = rows.filter({ hasText: id }).first();
    await expect.soft(row, `${id} amount`).toContainText(money(cents(o.amount)));
    await expect.soft(row, `${id} date`).toContainText(fmtDate(o.date));
    await expect.soft(row, `${id} status`).toContainText(o.status);
    await expect.soft(row, `${id} customer`).toContainText(o.customer);
    await expect.soft(row, `${id} category`).toContainText(o.category);
  }
  const all = await rows.allInnerTexts();
  const dataRows = all.filter((t) => /ORD-\d+/.test(t));
  for (const t of dataRows) {
    const o = BY_ID.get(t.match(/ORD-\d+/)![0])!;
    expect.soft(t, `status word in row ${o.id}`).toContain(o.status);
  }
  const body = await page.locator('body').innerText();
  expect(body).not.toMatch(/\bundefined\b|\bNaN\b|\bnull\b/);
});

test('B-17: column headings are Order, Date, Customer, Category, Status, Amount', async ({ page }) => {
  await open(page);
  const heads = (await table(page).getByRole('columnheader').allInnerTexts()).map((t) => t.replace(/\s+/g, ' ').trim());
  const want = ['Order', 'Date', 'Customer', 'Category', 'Status', 'Amount'];
  expect(heads.length, JSON.stringify(heads)).toBe(6);
  want.forEach((w, i) => expect.soft(heads[i], `column ${i + 1}`).toMatch(new RegExp(`^${w}\\b`, 'i')));
});

test('B-18: shows "Loading orders…" while the data file is loading', async ({ page }) => {
  await routeOrders(page, async (text) => ({ status: 200, body: text, delay: 2500 }));
  await page.goto(HOME);
  await expect(page.getByText('Loading orders…').filter({ visible: true }).first()).toBeVisible();
  await expect.poll(() => rowIds(page), { timeout: 10_000 }).toHaveLength(60);
});

test('B-19: a failed load (HTTP 500) shows the brief error message, not a blank page', async ({ page }) => {
  await routeOrders(page, async () => ({ status: 500, body: 'Internal Server Error' }));
  await page.goto(HOME);
  await expect(
    page.getByText('Sorry, we couldn’t load the orders. Please refresh the page to try again.')
      .or(page.getByText("Sorry, we couldn't load the orders. Please refresh the page to try again."))
      .filter({ visible: true }).first(),
  ).toBeVisible({ timeout: 10_000 });
});

test('B-20: an invalid data file shows the brief error message, not a blank page', async ({ page }) => {
  await routeOrders(page, async () => ({ status: 200, body: '{"ORD-1001": not valid json' }));
  await page.goto(HOME);
  await expect(
    page.getByText('Sorry, we couldn’t load the orders. Please refresh the page to try again.')
      .or(page.getByText("Sorry, we couldn't load the orders. Please refresh the page to try again."))
      .filter({ visible: true }).first(),
  ).toBeVisible({ timeout: 10_000 });
});

test('B-21: orders come from the data file at run time (a different file → different table)', async ({ page }) => {
  const two: Order[] = [
    { id: 'ORD-2001', date: '2026-12-01', customer: 'Judge Alpha', category: 'Bread', status: 'Paid', amount: 12.5 },
    { id: 'ORD-2002', date: '2026-12-02', customer: 'Judge Beta', email: 'b@example.com', category: 'Cakes', status: 'Pending', amount: 1000 },
  ];
  await routeOrders(page, async (text) => {
    const parsed = JSON.parse(text);
    const body = Array.isArray(parsed) ? two : Object.fromEntries(Object.entries(parsed).map(([k, v]) => [k, Array.isArray(v) ? two : v]));
    return { status: 200, body: JSON.stringify(body) };
  });
  await page.goto(HOME);
  await expectRows(page, ['ORD-2002', 'ORD-2001']);
  await expectFigure(page, 'Orders', ['2']);
  await expectFigure(page, 'Awaiting payment', ['1 order · $1,000.00']);
});

test('B-22: on a phone (375px) the page itself does not scroll sideways and the table is reachable', async ({ page }) => {
  await page.setViewportSize({ width: 375, height: 800 });
  await open(page);
  const o = await horizontalOverflow(page);
  expect(o.scrollWidth).toBeLessThanOrEqual(o.innerWidth);
  await expect(table(page)).toBeVisible();
});

// ---------- generic production checks ----------
// Each check runs on the dashboard after its orders have loaded, so a page that
// never shows the dashboard cannot pass a generic check.
const PAGES = [HOME];
async function loaded(page: Page) {
  await expect.poll(() => rowIds(page), { timeout: 10_000, message: 'dashboard loads its 60 orders' }).toHaveLength(60);
}
test('B-40: no console errors', async ({ page }) => {
  const w = watch(page);
  await page.goto(HOME);
  await loaded(page);
  await page.waitForTimeout(400);
  expect(w.consoleErrors).toEqual([]);
});
test('B-41: no failed requests', async ({ page }) => {
  const w = watch(page);
  await page.goto(HOME);
  await loaded(page);
  await page.waitForTimeout(400);
  expect(w.failedRequests).toEqual([]);
});
test('B-42: no horizontal overflow at 375px', async ({ page }) => {
  await page.setViewportSize({ width: 375, height: 800 });
  await page.goto(HOME);
  await loaded(page);
  const o = await horizontalOverflow(page);
  expect(o.scrollWidth).toBeLessThanOrEqual(o.innerWidth);
});
test('B-43: no serious/critical axe violations (loaded state)', async ({ page }) => {
  await open(page);
  expect(await axeSeriousCritical(page)).toEqual([]);
});
test('B-44: page has a title and a meta description', async ({ page }) => {
  await open(page);
  await checkMeta(page, PAGES);
});
test('B-45: an unknown URL returns 404 (while the dashboard itself is served)', async ({ page, request }) => {
  await open(page);
  const r = await request.get('/judge-no-such-page-7f3a');
  expect(r.status()).toBe(404);
});
test('B-46: no requests to outside services or trackers', async ({ page }) => {
  const w = watch(page);
  await page.goto(HOME);
  await loaded(page);
  await page.waitForTimeout(400);
  expect(w.foreignRequests).toEqual([]);
});
