import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const read = (name, encoding) => readFile(new URL(`public/${name}`, import.meta.url), encoding);
const html = await read('index.html', 'utf8');
const tag = name => html.match(new RegExp(`<meta (?:property|name)="${name}" content="([^"]*)">`))?.[1];

test('the share image is a small 1200 by 630 PNG that matches its tags', async () => {
  const url = new URL(tag('og:image'));
  assert.equal(url.origin, 'https://freetypist.com');
  const image = await read(url.pathname.slice(1));
  assert.equal(image.subarray(0, 8).toString('latin1'), '\x89PNG\r\n\x1a\n');
  assert.deepEqual([image.readUInt32BE(16), image.readUInt32BE(20)], [1200, 630]);
  assert.deepEqual([tag('og:image:width'), tag('og:image:height')], ['1200', '630']);
  assert.ok(image.length < 300_000, `${image.length} bytes`);
  assert.ok(tag('og:image:alt'));
  assert.equal(tag('twitter:card'), 'summary_large_image');
});

test('the large page icon is a small file', async () => {
  const [, name] = html.match(/<span class="app-key"><img [^>]*src="\/([^"]+)"/);
  const icon = await read(name);
  assert.ok(icon.length < 40_000, `${name}: ${icon.length} bytes`);
});

test('robots.txt allows crawling and points to a sitemap of the canonical page', async () => {
  const robots = await read('robots.txt', 'utf8');
  assert.match(robots, /^User-agent: \*\nAllow: \/$/m);
  assert.doesNotMatch(robots, /^Disallow:/mi);
  assert.match(robots, /^Sitemap: https:\/\/freetypist\.com\/sitemap\.xml$/m);
  const pages = [...(await read('sitemap.xml', 'utf8')).matchAll(/<loc>([^<]*)<\/loc>/g)].map(match => match[1]);
  assert.deepEqual(pages, [html.match(/<link rel="canonical" href="([^"]*)">/)[1]]);
});

test('llms.txt leaves out release details that change', async () => {
  const text = await read('llms.txt', 'utf8');
  assert.match(text, /^# FreeTypist\n/);
  assert.doesNotMatch(text, /\d+\.\d+|\d\s?[KMG]B\b/i);
});
