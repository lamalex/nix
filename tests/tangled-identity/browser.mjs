import assert from 'node:assert/strict';
import { createRequire } from 'node:module';

export async function browserLogin(account, { origin, pds, directory, bobbin, knot }) {
  const { chromium } = createRequire(`${process.env.WEB_ROOT}/package.json`)('playwright');
  const browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
  try {
    const tab = await browser.newPage();
    tab.setDefaultTimeout(45000);
    const unexpected = new Set();
    tab.on('request', req => {
      const url = new URL(req.url());
      if (![origin, pds, directory, bobbin, knot].includes(url.origin)) unexpected.add(url.origin);
    });
    const errors = [];
    let timelineLoaded = false;
    tab.on('pageerror', err => errors.push(err.name));
    tab.on('response', res => {
      if (res.ok() && res.url().split('?')[0] === `${bobbin}/xrpc/org.tangled.feed.getTimeline`) timelineLoaded = true;
      if (res.status() >= 500) errors.push(`${res.status()} ${new URL(res.url()).pathname}`);
    });
    await tab.goto(`${origin}/login`, { waitUntil: 'networkidle' });
    const handle = tab.getByLabel('Handle', { exact: true });
    await handle.fill(account.handle);
    const authorization = tab.waitForRequest(req => req.url().startsWith(`${pds}/oauth/authorize?`));
    await handle.press('Enter');
    assert.equal(await (await authorization).headerValue('sec-fetch-site'), 'same-site');
    const password = tab.locator('input[type=password]');
    await password.waitFor();
    assert.equal(new URL(tab.url()).origin, pds);
    await password.fill(account.password);
    await tab.getByRole('button', { name: 'Sign in', exact: true }).click();
    await tab.getByRole('button', { name: 'Authorize', exact: true }).click();
    await tab.waitForURL(url => url.origin === origin && !url.pathname.startsWith('/oauth'));
    await tab.waitForFunction(did => localStorage.getItem('tangled.currentDid') === did &&
      localStorage.getItem(`atcute-oauth:sessions:${did}`) !== null, account.did);
    await tab.waitForLoadState('networkidle');
    assert.deepEqual([...unexpected], []);
    assert.deepEqual(errors, []);
    assert.ok(timelineLoaded, 'Expected a successful timeline response from Bobbin');
    const cookies = await tab.context().cookies(bobbin);
    assert.ok(cookies.some(c => c.name === '__Host-tangled.api.viewer' && c.secure && c.httpOnly));
    console.log('Chromium verified private Tangled login, account session and Bobbin viewer cookie');
  } finally {
    await browser.close();
  }
}
