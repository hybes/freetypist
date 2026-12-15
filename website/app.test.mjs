import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
import { transformSync } from 'esbuild';
import { errorAttributes, isVisitorNetworkFailure } from './monitoring.mjs';

const { code } = transformSync(readFileSync(new URL('./public/app.js', import.meta.url), 'utf8'), { format: 'cjs' });

async function loadPage(...responses) {
  const issues = [], logs = [], signals = [], delays = [];
  let warning;
  const download = {
    href: '/download', setAttribute(key, value) { this[key] = value; }, removeAttribute(key) { delete this[key]; },
  };
  const status = { textContent: 'Apple silicon · macOS 14+' };
  const demo = { dataset: {}, firstElementChild: {}, classList: { toggle() {} }, addEventListener() {}, setAttribute() {} };
  const log = { warn(message) { warning = message; logs.push('warn'); }, info: () => logs.push('info') };
  runInNewContext(code, {
    require: () => ({ captureException: error => issues.push(error), log, errorAttributes, isVisitorNetworkFailure }),
    window: {}, location: { href: 'https://freetypist.com/' }, navigator: { onLine: true },
    matchMedia: () => ({ matches: true, addEventListener() {} }),
    document: {
      querySelector: key => ({ '#download': download, '#release-status': status })[key] ?? demo,
      querySelectorAll: () => [], addEventListener() {},
    },
    performance, AbortSignal, clearTimeout,
    setTimeout(callback, delay) { delays.push(delay); callback(); },
    async fetch(path, { signal }) {
      assert.equal(path, '/release.json');
      signals.push(signal);
      const result = responses.shift();
      if (result instanceof Error) throw result;
      return result;
    },
  });
  await new Promise(resolve => setImmediate(resolve));
  return { issues, logs, warning, signals, delays, download, status };
}

const timeout = () => new DOMException('signal timed out', 'TimeoutError');

test('an online browser keeps the download link after two release timeouts and logs one warning', async () => {
  const page = await loadPage(timeout(), timeout());
  assert.deepEqual(page.issues, []);
  assert.deepEqual(page.logs, ['warn']);
  assert.equal(page.signals.length, 2);
  assert.notEqual(page.signals[0], page.signals[1]);
  assert.equal(page.delays.length, 1);
  assert.ok(page.delays[0] > 0 && page.delays[0] < 1000);
  assert.equal(page.download.href, '/download');
  assert.equal(page.download['aria-disabled'], undefined);
  assert.equal(page.status.textContent, 'Apple silicon · macOS 14+');
});

test('a timeout reading the release body can recover without reporting', async () => {
  const page = await loadPage({ ok: true, status: 200, async json() { throw timeout(); } },
    Response.json({ version: '1.5.0', minimumSystemVersion: '14.0', size: 3e6, notarised: true }));
  assert.match(page.status.textContent, /v1\.5\.0 · 3 MB/);
  assert.deepEqual(page.logs, []);
  assert.deepEqual(page.issues, []);
});

test('invalid release data still reports and disables the download without retrying', async () => {
  const page = await loadPage(Response.json({}));
  assert.equal(page.issues[0].name, 'TypeError');
  assert.equal(page.signals.length, 1);
  assert.equal(page.download.href, undefined);
  assert.equal(page.download['aria-disabled'], 'true');
});

test('transient HTTP failures get one retry and leave the independent download available', async () => {
  for (const status of [408, 429, 503]) {
    const page = await loadPage(new Response(null, { status }), new Response(null, { status }));
    assert.equal(page.signals.length, 2);
    assert.deepEqual(page.logs, ['warn']);
    assert.deepEqual(page.issues, []);
    assert.equal(page.download.href, '/download');
    assert.equal(page.download['aria-disabled'], undefined);
  }
});

test('a failed retry reports the final fault, not the first response', async () => {
  const page = await loadPage(new Response(null, { status: 503 }), new Response(null, { status: 403 }));
  assert.equal(page.signals.length, 2);
  assert.equal(page.issues.length, 1);
  assert.match(page.issues[0].message, /HTTP 403/);
});

test('a 503 can recover without logging or raising an issue', async () => {
  const page = await loadPage(new Response(null, { status: 503 }),
    Response.json({ version: '1.5.0', minimumSystemVersion: '14.0', size: 3e6, notarised: true }));
  assert.equal(page.signals.length, 2);
  assert.match(page.status.textContent, /v1\.5\.0 · 3 MB/);
  assert.deepEqual(page.logs, []);
  assert.deepEqual(page.issues, []);
});

test('a timeout after a 503 keeps the link and clears the stale HTTP status', async () => {
  const page = await loadPage(new Response(null, { status: 503 }), timeout());
  assert.equal(page.download.href, '/download');
  assert.deepEqual(page.logs, ['warn']);
  assert.match(page.warning, /TimeoutError/);
  assert.doesNotMatch(page.warning, /HTTP 503/);
  assert.deepEqual(page.issues, []);
});

test('a dropped connection still logs at info without retrying', async () => {
  const page = await loadPage(new TypeError('Failed to fetch'));
  assert.equal(page.signals.length, 1);
  assert.deepEqual(page.logs, ['info']);
  assert.deepEqual(page.issues, []);
});
