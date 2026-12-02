import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import worker from '../dist/server/index.js';
import { measurementIdFromConfig } from '../scripts/analytics-config.mjs';

const SLUGS = [
  'it-meetings',
  'product-management',
  'managers-and-1on1',
  'ai-assistant-mcp',
  'corporate-security-local-ai',
  'local-vs-cloud-transcription',
  'custdev-and-interviews',
  'hr-and-recruiting',
  'sales-and-account-management',
  'obsidian-knowledge-base',
  'project-management-and-analytics',
  'zoom',
  'kontur-tolk',
  'yandex-telemost',
  'google-meet',
  'telegram-calls',
];

const ORIGIN = 'https://getpisa.app';

async function get(pathname, method = 'GET') {
  return worker.fetch(new Request(`${ORIGIN}${pathname}`, { method }), {}, {});
}

function extractTagAttr(html, pattern) {
  const match = html.match(pattern);
  return match ? match[1] : null;
}

function parseJsonLd(html) {
  const raw = extractTagAttr(html, /<script type="application\/ld\+json">([\s\S]*?)<\/script>/);
  assert.ok(raw, 'Expected JSON-LD script block');
  return JSON.parse(raw);
}

test('serves hub, all 16 case pages, sitemap.xml and robots.txt with 200 and expected Content-Type', async () => {
  const htmlRoutes = ['/cases/', ...SLUGS.map(slug => `/cases/${slug}/`)];
  for (const route of htmlRoutes) {
    const res = await get(route);
    assert.equal(res.status, 200, `GET ${route} should return 200`);
    assert.equal(res.headers.get('content-type'), 'text/html; charset=utf-8');
    const head = await get(route, 'HEAD');
    assert.equal(head.status, 200, `HEAD ${route} should return 200`);
    assert.equal(await head.text(), '');
  }

  const sitemapRes = await get('/sitemap.xml');
  assert.equal(sitemapRes.status, 200);
  assert.equal(sitemapRes.headers.get('content-type'), 'application/xml; charset=utf-8');

  const robotsRes = await get('/robots.txt');
  assert.equal(robotsRes.status, 200);
  assert.equal(robotsRes.headers.get('content-type'), 'text/plain; charset=utf-8');
});

test('redirects non-canonical /cases URLs with 301', async () => {
  const redirects = [
    ['/cases', '/cases/'],
    ['/cases/index.html', '/cases/'],
    ['/cases/it-meetings', '/cases/it-meetings/'],
    ['/cases/it-meetings/index.html', '/cases/it-meetings/'],
    ['/cases/zoom', '/cases/zoom/'],
    ['/cases/zoom/index.html', '/cases/zoom/'],
  ];
  for (const [from, to] of redirects) {
    const res = await get(from);
    assert.equal(res.status, 301, `${from} should return 301`);
    assert.equal(res.headers.get('location'), to);
  }
});

test('returns 404 for unknown case slugs with or without trailing slash', async () => {
  for (const route of ['/cases/unknown-slug/', '/cases/unknown-slug', '/cases/unknown-slug/index.html']) {
    const res = await get(route);
    assert.equal(res.status, 404, `${route} should return 404`);
  }
});

test('ensures unique titles and descriptions across home, hub, and all 16 case pages', async () => {
  const routes = ['/', '/cases/', ...SLUGS.map(slug => `/cases/${slug}/`)];
  const titles = new Set();
  const descriptions = new Set();

  for (const route of routes) {
    const res = await get(route);
    assert.equal(res.status, 200);
    const html = await res.text();
    const title = extractTagAttr(html, /<title>([^<]+)<\/title>/);
    const description = extractTagAttr(html, /<meta name="description" content="([^"]+)">/);
    assert.ok(title, `Missing <title> on ${route}`);
    assert.ok(description, `Missing <meta name="description"> on ${route}`);
    assert.ok(!titles.has(title), `Duplicate <title> on ${route}: ${title}`);
    assert.ok(!descriptions.has(description), `Duplicate description on ${route}: ${description}`);
    titles.add(title);
    descriptions.add(description);
  }

  assert.equal(titles.size, 18);
  assert.equal(descriptions.size, 18);
});

test('includes canonical, OpenGraph tags, and valid JSON-LD on hub and every case page', async () => {
  const hubHtml = await (await get('/cases/')).text();
  assert.equal(extractTagAttr(hubHtml, /<link rel="canonical" href="([^"]+)">/), `${ORIGIN}/cases/`);
  const hubLd = parseJsonLd(hubHtml);
  const hubTypes = new Set((hubLd['@graph'] ?? []).map(node => node['@type']));
  assert.ok(hubTypes.has('CollectionPage'));
  assert.ok(hubTypes.has('BreadcrumbList'));

  for (const slug of SLUGS) {
    const route = `/cases/${slug}/`;
    const html = await (await get(route)).text();
    assert.equal(extractTagAttr(html, /<link rel="canonical" href="([^"]+)">/), `${ORIGIN}${route}`);
    assert.ok(extractTagAttr(html, /<meta property="og:title" content="([^"]+)">/), `Missing og:title on ${route}`);
    assert.ok(extractTagAttr(html, /<meta property="og:description" content="([^"]+)">/), `Missing og:description on ${route}`);

    const ld = parseJsonLd(html);
    const graph = ld['@graph'] ?? [];
    const byType = new Map(graph.map(node => [node['@type'], node]));
    assert.ok(byType.has('BreadcrumbList'), `Missing BreadcrumbList on ${route}`);
    assert.ok(byType.has('TechArticle'), `Missing TechArticle on ${route}`);
    assert.ok(byType.has('FAQPage'), `Missing FAQPage on ${route}`);
    assert.equal(byType.get('FAQPage').mainEntity.length, 4, `Expected 4 FAQ items on ${route}`);
  }
});

test('sitemap.xml contains all 18 URLs and robots.txt references sitemap.xml', async () => {
  const sitemap = await (await get('/sitemap.xml')).text();
  const locs = [...sitemap.matchAll(/<loc>([^<]+)<\/loc>/g)].map(m => m[1]);
  const expected = [
    `${ORIGIN}/`,
    `${ORIGIN}/cases/`,
    ...SLUGS.map(slug => `${ORIGIN}/cases/${slug}/`),
  ];
  assert.deepEqual(locs, expected);

  const robots = await (await get('/robots.txt')).text();
  assert.match(robots, /^User-agent: \*\nAllow: \/\nSitemap: https:\/\/getpisa\.app\/sitemap\.xml\n$/);
});

test('all internal /cases/ and /assets/ links across HTML pages resolve in ASSETS', async () => {
  const pageRoutes = ['/', '/cases/', ...SLUGS.map(slug => `/cases/${slug}/`)];
  const checkedPaths = new Map();

  for (const route of pageRoutes) {
    const html = await (await get(route)).text();
    const refs = [...html.matchAll(/\b(?:href|src)="([^"]+)"/g)].map(m => m[1]);
    for (const ref of refs) {
      if (ref.startsWith('http://') || ref.startsWith('https://') || ref.startsWith('#')) continue;
      const resolved = new URL(ref, `${ORIGIN}${route}`).pathname;
      if (!resolved.startsWith('/cases/') && !resolved.startsWith('/assets/')) continue;
      if (!checkedPaths.has(resolved)) {
        const res = await get(resolved);
        checkedPaths.set(resolved, res.status);
      }
      assert.equal(checkedPaths.get(resolved), 200, `Broken reference ${ref} (resolved ${resolved}) on ${route}`);
    }
  }
});

test('injects pisa-ga-measurement-id meta tag into all HTML pages when configured', async () => {
  const config = JSON.parse(await readFile(new URL('../analytics.json', import.meta.url), 'utf8'));
  const measurementId = measurementIdFromConfig(config);
  const pageRoutes = ['/', '/cases/', ...SLUGS.map(slug => `/cases/${slug}/`)];

  for (const route of pageRoutes) {
    const html = await (await get(route)).text();
    if (measurementId) {
      assert.match(
        html,
        new RegExp(`<meta name="pisa-ga-measurement-id" content="${measurementId}">`),
        `Missing GA meta tag on ${route}`,
      );
    } else {
      assert.doesNotMatch(html, /name="pisa-ga-measurement-id"/);
    }
  }
});

test('local-vs-cloud-transcription renders comparison table with both comparison columns', async () => {
  const res = await get('/cases/local-vs-cloud-transcription/');
  assert.equal(res.status, 200);
  const html = await res.text();
  const tableMatch = html.match(/<table class="comparison-table">([\s\S]*?)<\/table>/);
  assert.ok(tableMatch, 'Expected <table class="comparison-table">');
  const thead = tableMatch[1].match(/<thead>([\s\S]*?)<\/thead>/)?.[1] ?? '';
  const headers = [...thead.matchAll(/<th[^>]*>([\s\S]*?)<\/th>/g)].map(m => m[1].trim());
  assert.equal(headers.length, 3, 'Expected criterion header and two comparison columns');
  assert.ok(headers[1].length > 0 && headers[2].length > 0);
  const tbody = tableMatch[1].match(/<tbody>([\s\S]*?)<\/tbody>/)?.[1] ?? '';
  const rows = [...tbody.matchAll(/<tr>([\s\S]*?)<\/tr>/g)];
  assert.ok(rows.length >= 4, 'Expected comparison rows');
  for (const row of rows) {
    const cells = [...row[1].matchAll(/<td[^>]*>([\s\S]*?)<\/td>/g)];
    assert.equal(cells.length, 2, 'Each comparison row should have two comparison cells');
  }
});
