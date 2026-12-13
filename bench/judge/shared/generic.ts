// Shared helpers for the hidden judge suites.
// Only user-facing locators (role / label / text / placeholder) are used to find
// contender UI. Structural CSS (`body *`, `img`, `a[href]`) is used only for
// whole-page scans (overflow, alt text, link crawl), never for contender classes/ids.
import { expect, type Page, type Locator, type TestInfo } from '@playwright/test';
import AxeBuilder from '@axe-core/playwright';

export type PageWatch = {
  consoleErrors: string[];
  failedRequests: string[];
  foreignRequests: string[];
};

/** Start recording console errors, page errors, failed / >=400 requests and
 *  requests to any origin other than BASE_URL. Call before goto. */
export function watch(page: Page): PageWatch {
  const base = new URL(process.env.BASE_URL!);
  const w: PageWatch = { consoleErrors: [], failedRequests: [], foreignRequests: [] };
  page.on('console', (m) => {
    if (m.type() === 'error') w.consoleErrors.push(`console: ${m.text()}`);
  });
  page.on('pageerror', (e) => w.consoleErrors.push(`pageerror: ${e.message}`));
  page.on('requestfailed', (r) => {
    // Navigations away (e.g. we goto the next page) can abort in-flight requests; ignore aborts.
    const f = r.failure()?.errorText || '';
    if (/abort|cancel/i.test(f)) return;
    w.failedRequests.push(`${r.method()} ${r.url()} failed: ${f}`);
  });
  page.on('response', (r) => {
    if (r.status() >= 400) w.failedRequests.push(`${r.request().method()} ${r.url()} -> ${r.status()}`);
  });
  page.on('request', (r) => {
    const u = r.url();
    if (/^(data|blob|about):/.test(u)) return;
    try {
      if (new URL(u).origin !== base.origin) w.foreignRequests.push(u);
    } catch {
      /* ignore */
    }
  });
  return w;
}

export async function settle(page: Page, ms = 400) {
  await page.waitForLoadState('load');
  await page.waitForTimeout(ms);
}

export async function horizontalOverflow(page: Page): Promise<{ scrollWidth: number; innerWidth: number }> {
  return page.evaluate(() => ({
    scrollWidth: Math.max(document.documentElement.scrollWidth, document.body ? document.body.scrollWidth : 0),
    innerWidth: window.innerWidth,
  }));
}

export async function axeSeriousCritical(page: Page): Promise<string[]> {
  const res = await new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']).analyze();
  return res.violations
    .filter((v) => v.impact === 'serious' || v.impact === 'critical')
    .map((v) => `${v.id} (${v.impact}) x${v.nodes.length}`);
}

export async function titleAndDescription(page: Page): Promise<{ title: string; description: string }> {
  return page.evaluate(() => ({
    title: document.title.trim(),
    description: (document.querySelector('meta[name="description"]')?.getAttribute('content') || '').trim(),
  }));
}

/** Pages are given as paths relative to BASE_URL. Each check covers every page;
 *  soft assertions report every failing page, the test fails if any page fails. */
export async function checkConsoleClean(page: Page, paths: string[]) {
  for (const p of paths) {
    const w = watch(page);
    const resp = await page.goto(p);
    expect.soft(resp?.status() ?? 0, `status of ${p}`).toBeLessThan(400);
    await settle(page, 600);
    expect.soft(w.consoleErrors, `console/page errors on ${p}`).toEqual([]);
    page.removeAllListeners('console');
    page.removeAllListeners('pageerror');
    page.removeAllListeners('requestfailed');
    page.removeAllListeners('response');
    page.removeAllListeners('request');
  }
}

export async function checkNoFailedRequests(page: Page, paths: string[]) {
  for (const p of paths) {
    const w = watch(page);
    const resp = await page.goto(p);
    expect.soft(resp?.status() ?? 0, `status of ${p}`).toBeLessThan(400);
    await settle(page, 600);
    expect.soft(w.failedRequests, `failed requests on ${p}`).toEqual([]);
    page.removeAllListeners('console');
    page.removeAllListeners('pageerror');
    page.removeAllListeners('requestfailed');
    page.removeAllListeners('response');
    page.removeAllListeners('request');
  }
}

export async function checkNoForeignRequests(page: Page, paths: string[]) {
  for (const p of paths) {
    const w = watch(page);
    const resp = await page.goto(p);
    expect.soft(resp?.status() ?? 0, `status of ${p}`).toBeLessThan(400);
    await settle(page, 600);
    expect.soft(w.foreignRequests, `requests to outside services on ${p}`).toEqual([]);
    page.removeAllListeners('console');
    page.removeAllListeners('pageerror');
    page.removeAllListeners('requestfailed');
    page.removeAllListeners('response');
    page.removeAllListeners('request');
  }
}

export async function checkNoOverflow375(page: Page, paths: string[]) {
  await page.setViewportSize({ width: 375, height: 800 });
  for (const p of paths) {
    const resp = await page.goto(p);
    expect.soft(resp?.status() ?? 0, `status of ${p}`).toBeLessThan(400);
    await settle(page);
    const o = await horizontalOverflow(page);
    expect.soft(o.scrollWidth, `horizontal overflow at 375px on ${p}`).toBeLessThanOrEqual(o.innerWidth);
  }
}

export async function checkAxe(page: Page, paths: string[]) {
  for (const p of paths) {
    const resp = await page.goto(p);
    expect.soft(resp?.status() ?? 0, `status of ${p}`).toBeLessThan(400);
    await settle(page);
    expect.soft(await axeSeriousCritical(page), `axe serious/critical on ${p}`).toEqual([]);
  }
}

export async function checkMeta(page: Page, paths: string[]) {
  const titles: string[] = [];
  for (const p of paths) {
    const r = await page.goto(p);
    expect.soft(r?.status(), `status of ${p}`).toBeLessThan(400);
    const m = await titleAndDescription(page);
    expect.soft(m.title, `<title> on ${p}`).not.toBe('');
    expect.soft(m.description, `meta description on ${p}`).not.toBe('');
    titles.push(m.title);
  }
  expect.soft(new Set(titles).size, `titles should be unique: ${JSON.stringify(titles)}`).toBe(titles.length);
}

// ---------- form helpers (label-based) ----------

export function escapeRe(s: string) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

/** Normalise curly apostrophes so ’ and ' compare equal; everything else is literal. */
export function msgRe(msg: string): RegExp {
  return new RegExp(escapeRe(msg).replace(/'/g, "['’]"));
}

export async function tagOf(l: Locator): Promise<string> {
  return l.evaluate((el) => el.tagName.toLowerCase());
}

/** Fill a labelled date control with an ISO date. Native date inputs take
 *  YYYY-MM-DD; a text field is typed as DD/MM/YYYY (Australian format). */
export async function fillDate(ctl: Locator, iso: string) {
  const type = ((await ctl.getAttribute('type')) || '').toLowerCase();
  if (type === 'date') {
    await ctl.fill(iso);
  } else {
    const [y, m, d] = iso.split('-');
    await ctl.fill('');
    await ctl.pressSequentially(`${d}/${m}/${y}`);
  }
  await ctl.dispatchEvent('change');
  await ctl.blur();
}

const CONTROL_CSS =
  'input:not([type=radio]):not([type=checkbox]):not([type=hidden]):not([type=submit]):not([type=button]), select, textarea, [role=combobox], [role=textbox], [role=spinbutton], [role=listbox]';

/** The visible form control (input/select/textarea/combobox…) whose label matches.
 *  Links or buttons whose aria-label happens to match (e.g. "Email us",
 *  "Saltwater Physio home") are excluded. */
export function field(page: Page, label: RegExp): Locator {
  return page.getByLabel(label).and(page.locator(CONTROL_CSS)).filter({ visible: true }).first();
}

/** The radio group / group (fieldset+legend) / listbox whose accessible name matches. */
export function groupOf(page: Page, label: RegExp): Locator {
  return page
    .getByRole('radiogroup', { name: label })
    .or(page.getByRole('group', { name: label }))
    .or(page.getByRole('listbox', { name: label }))
    .filter({ visible: true })
    .last(); // innermost-last: if groups nest, getByRole order puts the outer one first
}

async function selectField(page: Page, label: RegExp): Promise<Locator | null> {
  const f = field(page, label);
  if ((await f.count()) > 0 && (await tagOf(f)) === 'select') return f;
  return null;
}

/** Click a radio even when it is visually hidden behind a styled label. */
async function pickRadio(radio: Locator) {
  try {
    await radio.check({ timeout: 2000 });
  } catch {
    await radio.evaluate((el) => {
      const input = el as HTMLInputElement;
      const lab = input.labels && input.labels[0];
      if (lab) (lab as HTMLElement).click();
      else input.click();
    });
  }
}

/** Choose an option in a labelled control: a <select> (by option text) or a
 *  radio group / button group (by accessible name). */
export async function chooseIn(page: Page, label: RegExp, option: RegExp) {
  const sel = await selectField(page, label);
  if (sel) {
    const texts = await sel.locator('option').allTextContents();
    const idx = texts.findIndex((t) => option.test(t.trim()));
    if (idx < 0) throw new Error(`no option ${option} in ${label}: ${JSON.stringify(texts)}`);
    await sel.selectOption({ index: idx });
    return;
  }
  const group = groupOf(page, label);
  const scope = (await group.count()) > 0 ? group : page;
  const radio = scope.getByRole('radio', { name: option });
  if ((await radio.count()) > 0) {
    await pickRadio(radio.first());
    return;
  }
  const opt = scope.getByRole('option', { name: option });
  if ((await opt.count()) > 0) {
    await opt.first().click();
    return;
  }
  await scope.getByRole('button', { name: option }).first().click();
}

/** Accessible-name-ish text and state of each choice inside a group element. */
async function groupChoices(group: Locator) {
  return group.evaluate((g) => {
    const norm = (t: string | null | undefined) => (t || '').replace(/\s+/g, ' ').trim();
    const nameOf = (el: Element) => {
      const input = el as HTMLInputElement;
      if (input.labels && input.labels.length) return norm(input.labels[0].textContent);
      if (el.getAttribute('aria-label')) return norm(el.getAttribute('aria-label'));
      const lb = el.getAttribute('aria-labelledby');
      if (lb) return norm(lb.split(/\s+/).map((id) => document.getElementById(id)?.textContent || '').join(' '));
      return norm(el.textContent);
    };
    const shown = (el: Element) => {
      const r = (el as HTMLElement).getBoundingClientRect();
      if (r.width > 0 && r.height > 0 && getComputedStyle(el).visibility !== 'hidden') return true;
      const lab = (el as HTMLInputElement).labels?.[0] as HTMLElement | undefined;
      return !!lab && lab.getBoundingClientRect().width > 0;
    };
    return [...g.querySelectorAll('input[type=radio], [role=radio], [role=option], button')]
      .filter((el) => shown(el))
      .map((el) => ({
        name: nameOf(el),
        enabled: !el.matches(':disabled') && el.getAttribute('aria-disabled') !== 'true',
        checked:
          (el as HTMLInputElement).checked === true ||
          el.getAttribute('aria-checked') === 'true' ||
          el.getAttribute('aria-selected') === 'true' ||
          el.getAttribute('aria-pressed') === 'true',
      }));
  });
}

/** The choosable option texts of a labelled select or radio group. A disabled
 *  select, a placeholder option (empty value, or disabled) and disabled radios
 *  count as nothing pickable. */
export async function choicesIn(page: Page, label: RegExp): Promise<{ found: boolean; disabled: boolean; choices: string[] }> {
  const sel = await selectField(page, label);
  if (sel) {
    const info = await sel.evaluate((s: HTMLSelectElement) => ({
      disabled: s.disabled,
      choices: s.disabled ? [] : [...s.options].filter((o) => o.value !== '' && !o.disabled).map((o) => o.textContent!.trim()),
    }));
    return { found: true, ...info };
  }
  const group = groupOf(page, label);
  if ((await group.count()) === 0) return { found: false, disabled: true, choices: [] };
  const choices = (await groupChoices(group)).filter((c) => c.enabled).map((c) => c.name);
  return { found: true, disabled: choices.length === 0, choices };
}

/** What is currently chosen in a labelled select (option text, empty if the
 *  value is "") or group (names of checked choices). */
export async function chosenIn(page: Page, label: RegExp): Promise<{ found: boolean; chosen: string[] }> {
  const sel = await selectField(page, label);
  if (sel) {
    const v = await sel.evaluate((s: HTMLSelectElement) => {
      const o = s.options[s.selectedIndex];
      return !o || s.value === '' || o.disabled ? [] : [o.textContent!.trim()];
    });
    return { found: true, chosen: v };
  }
  const group = groupOf(page, label);
  if ((await group.count()) === 0) return { found: false, chosen: [] };
  return { found: true, chosen: (await groupChoices(group)).filter((c) => c.checked).map((c) => c.name) };
}

/** Is the field marked invalid and is the message tied to it
 *  (accessible description via aria-describedby, or aria-errormessage)? */
export async function fieldErrorLinked(field: Locator, msg: RegExp): Promise<boolean> {
  const info = await field.evaluate((el) => {
    const ids = (a: string | null) => (a || '').split(/\s+/).filter(Boolean);
    const text = (idList: string[]) => idList.map((id) => document.getElementById(id)?.textContent || '').join(' ');
    return {
      invalid: el.getAttribute('aria-invalid') === 'true',
      described: text(ids(el.getAttribute('aria-describedby'))),
      errmsg: text(ids(el.getAttribute('aria-errormessage'))),
    };
  });
  return info.invalid && (msg.test(info.described) || msg.test(info.errmsg));
}

export function projectIs(testInfo: TestInfo, name: string) {
  return testInfo.project.name === name;
}
