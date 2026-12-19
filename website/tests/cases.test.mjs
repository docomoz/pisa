import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { runInNewContext } from 'node:vm';
import worker from '../dist/server/index.js';
import { measurementIdFromConfig } from '../scripts/analytics-config.mjs';
import { CASE_OG_CARDS } from '../content/cases/og.mjs';
import { CASE_OG_CARDS_EN } from '../content/cases/en/og.mjs';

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

test('includes canonical, OpenGraph tags, and valid JSON-LD on RU hub and every RU case page', async () => {
  const homeOgImage = `${ORIGIN}/assets/og-image.png`;
  const expectedCaseOgSlugs = ['cases', ...SLUGS];
  assert.deepEqual(CASE_OG_CARDS.map(card => card.slug), expectedCaseOgSlugs);

  const ogUrls = new Set();
  const assertOgAndMetaLengths = async (html, route, expectedOgImage) => {
    const title = extractTagAttr(html, /<title>([^<]+)<\/title>/);
    const description = extractTagAttr(html, /<meta name="description" content="([^"]+)">/);
    assert.ok(title && title.length <= 68, `Title too long (${title?.length}) on ${route}: ${title}`);
    assert.ok(description && description.length <= 170, `Description too long (${description?.length}) on ${route}`);
    assert.ok(extractTagAttr(html, /<meta property="og:title" content="([^"]+)">/), `Missing og:title on ${route}`);
    assert.ok(extractTagAttr(html, /<meta property="og:description" content="([^"]+)">/), `Missing og:description on ${route}`);
    const ogImage = extractTagAttr(html, /<meta property="og:image" content="([^"]+)">/);
    assert.equal(ogImage, expectedOgImage, `Unexpected og:image on ${route}`);
    assert.notEqual(ogImage, homeOgImage, `Expected unique og:image distinct from homepage on ${route}`);
    ogUrls.add(ogImage);
    assert.equal(extractTagAttr(html, /<meta property="og:image:type" content="([^"]+)">/), 'image/png', `Unexpected og:image:type on ${route}`);
    assert.equal(extractTagAttr(html, /<meta property="og:image:width" content="([^"]+)">/), '1200', `Unexpected og:image:width on ${route}`);
    assert.equal(extractTagAttr(html, /<meta property="og:image:height" content="([^"]+)">/), '630', `Unexpected og:image:height on ${route}`);
    const ogAlt = extractTagAttr(html, /<meta property="og:image:alt" content="([^"]+)">/);
    assert.ok(ogAlt && ogAlt.trim().length > 0, `Missing og:image:alt on ${route}`);
    assert.equal(extractTagAttr(html, /<meta name="twitter:image" content="([^"]+)">/), expectedOgImage, `Unexpected twitter:image on ${route}`);

    const assetPath = new URL(expectedOgImage).pathname;
    const imgGet = await get(assetPath, 'GET');
    assert.equal(imgGet.status, 200, `GET ${assetPath} should return 200`);
    assert.equal(imgGet.headers.get('content-type'), 'image/png');
    const bytes = new Uint8Array(await imgGet.arrayBuffer());
    assert.equal(imgGet.headers.get('content-length'), String(bytes.byteLength));
    assert.deepEqual([...bytes.slice(0, 8)], [137, 80, 78, 71, 13, 10, 26, 10], `Invalid PNG header for ${assetPath}`);
    assert.equal(String.fromCharCode(...bytes.slice(12, 16)), 'IHDR');
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    assert.equal(view.getUint32(16), 1200, `Unexpected width for ${assetPath}`);
    assert.equal(view.getUint32(20), 630, `Unexpected height for ${assetPath}`);

    const imgHead = await get(assetPath, 'HEAD');
    assert.equal(imgHead.status, 200, `HEAD ${assetPath} should return 200`);
    assert.equal(imgHead.headers.get('content-type'), 'image/png');
    assert.equal(imgHead.headers.get('content-length'), String(bytes.byteLength));
    assert.equal((await imgHead.arrayBuffer()).byteLength, 0);
  };

  const hubHtml = await (await get('/ru/cases/')).text();
  assert.equal(extractTagAttr(hubHtml, /<link rel="canonical" href="([^"]+)">/), `${ORIGIN}/ru/cases/`);
  await assertOgAndMetaLengths(hubHtml, '/ru/cases/', `${ORIGIN}/assets/og/cases.png`);
  const hubLd = parseJsonLd(hubHtml);
  const hubTypes = new Set((hubLd['@graph'] ?? []).map(node => node['@type']));
  assert.ok(hubTypes.has('CollectionPage'));
  assert.ok(hubTypes.has('BreadcrumbList'));

  for (const slug of SLUGS) {
    const route = `/ru/cases/${slug}/`;
    const html = await (await get(route)).text();
    assert.equal(extractTagAttr(html, /<link rel="canonical" href="([^"]+)">/), `${ORIGIN}${route}`);
    await assertOgAndMetaLengths(html, route, `${ORIGIN}/assets/og/${slug}.png`);

    const ld = parseJsonLd(html);
    const graph = ld['@graph'] ?? [];
    const byType = new Map(graph.map(node => [node['@type'], node]));
    assert.ok(byType.has('BreadcrumbList'), `Missing BreadcrumbList on ${route}`);
    assert.ok(byType.has('TechArticle'), `Missing TechArticle on ${route}`);
    assert.ok(byType.has('FAQPage'), `Missing FAQPage on ${route}`);
    assert.equal(byType.get('FAQPage').mainEntity.length, 4, `Expected 4 FAQ items on ${route}`);
  }
  assert.equal(ogUrls.size, 17);
});

test('homepage keeps scenarios link quietly in footer only', async () => {
  const homeHtml = await (await get('/')).text();
  assert.doesNotMatch(homeHtml, /\bid="cases"/);
  const headerHtml = homeHtml.match(/<header[\s\S]*?<\/header>/)?.[0] ?? '';
  assert.ok(headerHtml.length > 0);
  assert.doesNotMatch(headerHtml, /\/cases\//);
  const footerHtml = homeHtml.match(/<footer[\s\S]*?<\/footer>/)?.[0] ?? '';
  assert.ok(footerHtml.length > 0);
  assert.match(footerHtml, /href="\/cases\/"/);

  const ruHomeHtml = await (await get('/ru/')).text();
  const ruHeaderHtml = ruHomeHtml.match(/<header[\s\S]*?<\/header>/)?.[0] ?? '';
  assert.doesNotMatch(ruHeaderHtml, /\/cases\//);
  const ruFooterHtml = ruHomeHtml.match(/<footer[\s\S]*?<\/footer>/)?.[0] ?? '';
  assert.match(ruFooterHtml, /href="\/ru\/cases\/"/);
});

test('sitemap.xml contains all 38 URLs and robots.txt references sitemap.xml', async () => {
  const sitemap = await (await get('/sitemap.xml')).text();
  const locs = [...sitemap.matchAll(/<loc>([^<]+)<\/loc>/g)].map(m => m[1]);
  const expected = [
    `${ORIGIN}/`,
    `${ORIGIN}/privacy/`,
    `${ORIGIN}/cases/`,
    ...SLUGS.map(slug => `${ORIGIN}/cases/${slug}/`),
    `${ORIGIN}/ru/`,
    `${ORIGIN}/ru/privacy/`,
    `${ORIGIN}/ru/cases/`,
    ...SLUGS.map(slug => `${ORIGIN}/ru/cases/${slug}/`),
  ];
  assert.deepEqual(locs, expected);

  const robots = await (await get('/robots.txt')).text();
  assert.match(robots, /^User-agent: \*\nAllow: \/\nSitemap: https:\/\/getpisa\.app\/sitemap\.xml\n$/);
});

test('all internal /cases/, /ru/cases/ and /assets/ links across HTML pages resolve in ASSETS', async () => {
  const pageRoutes = [
    '/', '/privacy/', '/ru/', '/ru/privacy/',
    '/cases/', ...SLUGS.map(slug => `/cases/${slug}/`),
    '/ru/cases/', ...SLUGS.map(slug => `/ru/cases/${slug}/`),
  ];
  const checkedPaths = new Map();

  for (const route of pageRoutes) {
    const html = await (await get(route)).text();
    const refs = [...html.matchAll(/\b(?:href|src)="([^"]+)"/g)].map(m => m[1]);
    for (const ref of refs) {
      if (ref.startsWith('http://') || ref.startsWith('https://') || ref.startsWith('#')) continue;
      const resolved = new URL(ref, `${ORIGIN}${route}`).pathname;
      if (!resolved.startsWith('/cases/') && !resolved.startsWith('/ru/cases/') && !resolved.startsWith('/assets/')) continue;
      // Large video assets are streamed from disk by scripts/serve.mjs instead of being base64-inlined into ASSETS.
      if (resolved === '/assets/demo.mp4') continue;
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

test('cases hub renders category filter buttons and matching hub-group sections', async () => {
  const html = await (await get('/cases/')).text();
  assert.match(html, /class="hub-filters"/);
  const expectedIds = ['all', 'it', 'management', 'ai', 'business', 'calls'];
  const buttonFilters = [...html.matchAll(/class="hub-filter"[^>]*data-filter="([^"]+)"/g)].map(m => m[1]);
  assert.deepEqual(buttonFilters, expectedIds);

  const sectionIds = [...html.matchAll(/class="section wrap hub-group"[^>]*data-category-id="([^"]+)"/g)].map(m => m[1]);
  assert.deepEqual(sectionIds, expectedIds.slice(1));
  assert.doesNotMatch(html, /class="section wrap hub-group"[^>]*hidden/);
});

test('script.js hub filter updates aria-pressed, hidden sections, status, and URL hash', async () => {
  const scriptSource = await readFile(new URL('../dist/script.js', import.meta.url), 'utf8');
  assert.match(scriptSource, /\.hub-filters/);

  const makeEl = (attrs = {}, textContent = '') => {
    const listeners = {};
    const el = {
      hidden: false,
      textContent,
      dataset: Object.fromEntries(
        Object.entries(attrs)
          .filter(([k]) => k.startsWith('data-'))
          .map(([k, v]) => [k.slice(5).replace(/-([a-z])/g, (_, c) => c.toUpperCase()), v]),
      ),
      getAttribute: name => attrs[name] ?? null,
      setAttribute: (name, value) => { attrs[name] = String(value); },
      addEventListener: (event, cb) => { listeners[event] = cb; },
      click: () => listeners.click?.(),
    };
    return el;
  };

  const runFilterHarness = (initialHash = '') => {
    const buttons = [
      makeEl({ 'data-filter': 'all', 'aria-pressed': 'true' }, 'Все 16'),
      makeEl({ 'data-filter': 'it', 'aria-pressed': 'false' }, 'IT и разработка 1'),
      makeEl({ 'data-filter': 'ai', 'aria-pressed': 'false' }, 'ИИ и база знаний 4'),
      makeEl({ 'data-filter': 'calls', 'aria-pressed': 'false' }, 'Звонки 5'),
    ];
    const groups = [
      makeEl({ 'data-category-id': 'it' }),
      makeEl({ 'data-category-id': 'ai' }),
      makeEl({ 'data-category-id': 'calls' }),
    ];
    const status = makeEl({});
    const historyCalls = [];
    const tracked = [];
    const hubFilters = { querySelectorAll: selector => (selector === '.hub-filter' ? buttons : []) };
    const document = {
      querySelectorAll: selector => (selector === '.hub-group' ? groups : []),
      querySelector: selector => {
        if (selector === '.hub-filters') return hubFilters;
        if (selector === '[data-hub-filter-status]') return status;
        return null;
      },
      documentElement: { classList: { add() {}, remove() {} } },
    };
    const window = {
      location: { pathname: '/cases/', search: '', hash: initialHash },
      history: { replaceState: (_s, _t, url) => historyCalls.push(url) },
      pisaTrack: (name, value) => tracked.push([name, value]),
      setTimeout,
      clearTimeout,
    };

    runInNewContext(scriptSource, { document, window, navigator: {}, URL });
    return { buttons, groups, status, historyCalls, tracked };
  };

  const state = runFilterHarness();
  state.buttons[2].click();
  state.buttons[2].click();
  assert.equal(state.buttons[0].getAttribute('aria-pressed'), 'false');
  assert.equal(state.buttons[2].getAttribute('aria-pressed'), 'true');
  assert.deepEqual(state.groups.map(g => g.hidden), [true, false, true]);
  assert.equal(state.status.textContent, 'Показана категория: ИИ и база знаний');
  assert.deepEqual(state.historyCalls, ['/cases/#cat-ai', '/cases/#cat-ai']);

  state.buttons[0].click();
  assert.equal(state.buttons[0].getAttribute('aria-pressed'), 'true');
  assert.deepEqual(state.groups.map(g => g.hidden), [false, false, false]);
  assert.equal(state.status.textContent, 'Показаны все сценарии');
  assert.deepEqual(state.historyCalls, ['/cases/#cat-ai', '/cases/#cat-ai', '/cases/']);
  assert.deepEqual(state.tracked, [
    ['cases_filter_select', 'ai'],
    ['cases_filter_select', 'all'],
  ]);

  const prefiltered = runFilterHarness('#cat-calls');
  assert.equal(prefiltered.buttons[3].getAttribute('aria-pressed'), 'true');
  assert.deepEqual(prefiltered.groups.map(g => g.hidden), [true, true, false]);
  assert.equal(prefiltered.historyCalls.length, 0);
  assert.deepEqual(prefiltered.tracked, []);
});

test('it-meetings uses dark screenshot inside .case-shot-dark', async () => {
  const html = await (await get('/ru/cases/it-meetings/')).text();
  const shotMatch = html.match(/<figure class="case-shot case-shot-dark">([\s\S]*?)<\/figure>/);
  assert.ok(shotMatch, 'Expected <figure class="case-shot case-shot-dark"> on /ru/cases/it-meetings/');
  assert.match(shotMatch[1], /href="\/assets\/meeting-dark\.png"/);
  assert.match(shotMatch[1], /src="\/assets\/meeting-dark\.png"/);

  const enHtml = await (await get('/cases/it-meetings/')).text();
  assert.match(enHtml, /<figure class="case-shot case-shot-dark">[\s\S]*?\/assets\/en\/meeting-dark\.png/);
});

test('every case page renders both hero and workflow screenshots and worker serves all 12 assets', async () => {
  for (const slug of SLUGS) {
    const route = `/cases/${slug}/`;
    const html = await (await get(route)).text();
    const shots = html.match(/<figure class="case-shot(?:\s+case-shot-dark)?">/g) ?? [];
    assert.equal(shots.length, 2, `Expected 2 <figure class="case-shot"> elements on ${route}, got ${shots.length}`);

    const heroSection = html.match(/<section class="case-hero wrap"[\s\S]*?<\/section>/)?.[0] ?? '';
    assert.match(heroSection, /<figure class="case-shot/, `Expected hero screenshot on ${route}`);

    const workflowSection = html.match(/<section class="section wrap" aria-labelledby="workflow-title">[\s\S]*?<\/section>/)?.[0] ?? '';
    assert.match(workflowSection, /<figure class="case-shot/, `Expected workflow screenshot on ${route}`);
  }

  const assets = [
    '/assets/meeting.png',
    '/assets/meeting-dark.png',
    '/assets/welcome.png',
    '/assets/search.png',
    '/assets/speaker-filter.png',
    '/assets/speaker-labeling.png',
    '/assets/term-labeling.png',
    '/assets/settings-voices.png',
    '/assets/settings-dictionary.png',
    '/assets/settings-mcp.png',
    '/assets/settings-recording.png',
    '/assets/settings-storage.png',
  ];
  for (const asset of assets) {
    const res = await get(asset);
    assert.equal(res.status, 200, `GET ${asset} should return 200`);
    assert.equal(res.headers.get('content-type'), 'image/png', `Unexpected content-type for ${asset}`);
    const bytes = new Uint8Array(await res.arrayBuffer());
    assert.deepEqual([...bytes.slice(0, 8)], [137, 80, 78, 71, 13, 10, 26, 10], `Invalid PNG header for ${asset}`);
  }
});

test('RU cases hub and pages reflect updated RAM requirements, MCP guidance, and remove stale wording', async () => {
  const routes = ['/ru/cases/', ...SLUGS.map(slug => `/ru/cases/${slug}/`)];
  for (const route of routes) {
    const html = await (await get(route)).text();
    assert.match(
      html,
      /от(?:\s|&nbsp;)+8(?:\s|&nbsp;)+ГБ(?:\s|&nbsp;)+RAM/,
      `Expected "от 8 ГБ RAM" on ${route}`,
    );
  }

  for (const slug of SLUGS) {
    const route = `/ru/cases/${slug}/`;
    const html = await (await get(route)).text();
    assert.doesNotMatch(
      html,
      /интернет(?:\s|&nbsp;)+нужен(?:\s|&nbsp;)+только(?:\s|&nbsp;)+для(?:\s|&nbsp;)+(?:первоначальной(?:\s|&nbsp;)+)?загрузки(?:\s|&nbsp;)+моделей(?:\s|&nbsp;)+и(?:\s|&nbsp;)+(?:проверки(?:\s|&nbsp;)+)?обновлений/i,
      `Found stale network wording on ${route}`,
    );
    assert.doesNotMatch(
      html,
      /в(?:\s|&nbsp;)+разделе(?:\s|&nbsp;)+«?MCP»?/iu,
      `Found stale "в разделе MCP" wording on ${route}`,
    );
    assert.doesNotMatch(
      html,
      /с(?:\s|&nbsp;)локальной или корпоративной моделью тексты не(?:\s|&nbsp;)выходят за(?:\s|&nbsp;)пределы вашего контура/i,
      `Found stale unconditional MCP perimeter wording on ${route}`,
    );
    assert.doesNotMatch(
      html,
      /бесшовно(?:\s|&nbsp;)+переключа|переключаются(?:\s|&nbsp;)+бесшовно|без(?:\s|&nbsp;)+остановки(?:\s|&nbsp;)+записи/i,
      `Found stale unconditional AirPods handoff wording on ${route}`,
    );
    assert.doesNotMatch(
      html,
      /режим(?:\s|&nbsp;)+экономии(?:\s|&nbsp;)+памяти/i,
      `Found stale 8 GB memory-saving mode wording on ${route}`,
    );
    assert.match(
      html,
      /Сервер запускается локально по(?:\s|&nbsp;)stdio только на(?:\s|&nbsp;)чтение, не(?:\s|&nbsp;)открывает портов и(?:\s|&nbsp;)не(?:\s|&nbsp;)передаёт аудио/,
      `Expected concise read-only stdio MCP summary on ${route}`,
    );
    assert.match(
      html,
      /codex mcp add pisa -- \/Applications\/Pisa\.app\/Contents\/Helpers\/pisa-mcp/,
      `Expected Codex MCP command on ${route}`,
    );
    assert.match(
      html,
      /data-lightbox[^>]*href="\/assets\/settings-mcp\.png"|href="\/assets\/settings-mcp\.png"[^>]*data-lightbox/,
      `Expected lightbox link to /assets/settings-mcp.png on ${route}`,
    );
    assert.match(
      html,
      /в(?:\s|&nbsp;)+разделе «Экспорт и(?:\s|&nbsp;)MCP»/,
      `Expected "в разделе «Экспорт и MCP»" on ${route}`,
    );
    assert.doesNotMatch(
      html,
      /Конфиденциальность и(?:\s|&nbsp;)безопасность → Файлы и(?:\s|&nbsp;)папки/,
      `Found stale Files & Folders permission hint on ${route}`,
    );
    assert.doesNotMatch(
      html,
      /Full(?:\s|&nbsp;)Disk(?:\s|&nbsp;)Access|Объекты входа/,
      `Found removed permission boilerplate on ${route}`,
    );
  }

  for (const slug of ['corporate-security-local-ai', 'local-vs-cloud-transcription']) {
    const html = await (await get(`/ru/cases/${slug}/`)).text();
    assert.match(
      html,
      /меньше(?:\s|&nbsp;)+12(?:\s|&nbsp;)+ГБ[\s\S]*?живая(?:\s|&nbsp;)+расшифровка[\s\S]*?турборежим/,
      `Expected explicit < 12 GB mode explanation on /ru/cases/${slug}/`,
    );
  }

  for (const slug of ['yandex-telemost', 'zoom', 'google-meet', 'kontur-tolk', 'telegram-calls', 'hr-and-recruiting']) {
    const html = await (await get(`/ru/cases/${slug}/`)).text();
    assert.match(
      html,
      /при(?:\s|&nbsp;)+переключении(?:\s|&nbsp;)+на(?:\s|&nbsp;)+AirPods[\s\S]*?переподключа/i,
      `Expected AirPods reconnection wording on /ru/cases/${slug}/`,
    );
  }

  const hubHtml = await (await get('/ru/cases/')).text();
  assert.match(hubHtml, /оформленный PDF/);
  const comparisonHtml = await (await get('/ru/cases/local-vs-cloud-transcription/')).text();
  assert.match(comparisonHtml, /Оформленный PDF/);
});

test('cases hub and pages wire mobile is-mobile detection, copy-link buttons, and omit &#8209; and U+2011', async () => {
  const hubHtml = await (await get('/cases/')).text();
  assert.match(hubHtml, /documentElement\.classList\.add\('is-mobile'\)/);
  assert.doesNotMatch(hubHtml, /&#8209;|\u2011/);
  assert.equal((hubHtml.match(/data-copy-link="https:\/\/getpisa\.app"/g) ?? []).length, 2);

  for (const slug of SLUGS) {
    const route = `/cases/${slug}/`;
    const html = await (await get(route)).text();
    assert.match(html, /documentElement\.classList\.add\('is-mobile'\)/);
    assert.doesNotMatch(html, /&#8209;|\u2011/, `Unexpected &#8209; or U+2011 in ${route}`);
    assert.match(html, /data-copy-link="https:\/\/getpisa\.app"/, `Expected header copy link on ${route}`);
    const canonicalCopyPattern = new RegExp(`data-copy-link="https://getpisa\\.app/cases/${slug}/"`, 'g');
    assert.equal((html.match(canonicalCopyPattern) ?? []).length, 2, `Expected hero and CTA canonical copy buttons on ${route}`);
  }
});

test('case pages render .faq-toggle accordion markup (1st open) and .mcp-doc-label', async () => {
  for (const slug of SLUGS) {
    const route = `/ru/cases/${slug}/`;
    const html = await (await get(route)).text();
    const faqSection = html.match(/<div class="faq-grid">([\s\S]*?)<\/div>\s*<\/section>/)?.[1] ?? '';
    assert.ok(faqSection, `Expected .faq-grid on ${route}`);
    const articles = [...faqSection.matchAll(/<article\b([^>]*)>([\s\S]*?)<\/article>/g)];
    assert.equal(articles.length, 4, `Expected 4 FAQ items on ${route}`);
    articles.forEach(([, attrs, body], index) => {
      assert.match(attrs, /\bfaq-item\b/, `Expected .faq-item on ${route} #${index + 1}`);
      const toggleMatch = body.match(/<button\b[^>]*class="faq-toggle"[^>]*aria-expanded="(true|false)"[^>]*>/);
      assert.ok(toggleMatch, `Missing .faq-toggle in FAQ #${index + 1} on ${route}`);
      assert.match(body, /class="faq-question"/, `Missing .faq-question on ${route}`);
      assert.match(body, /class="faq-chevron"/, `Missing .faq-chevron on ${route}`);
      if (index === 0) {
        assert.match(attrs, /\bis-open\b/, `Expected 1st FAQ item open on ${route}`);
        assert.equal(toggleMatch[1], 'true');
      } else {
        assert.doesNotMatch(attrs, /\bis-open\b/, `Expected FAQ #${index + 1} closed on ${route}`);
        assert.equal(toggleMatch[1], 'false');
      }
    });
    assert.match(html, /<a class="text-link mcp-doc-link"[^>]*><span class="mcp-doc-label">Все инструменты MCP<\/span>/, `Expected .mcp-doc-label on ${route}`);
  }
});

test('serves English root /cases/ hub and all 16 EN case pages with RU /ru/cases/ redirects, metadata, hreflang, and EN OG cards', async () => {
  // 301 canonical redirects for /ru/cases and legacy /en/cases
  const redirects = [
    ['/ru/cases', '/ru/cases/'],
    ['/ru/cases/index.html', '/ru/cases/'],
    ['/ru/cases/it-meetings', '/ru/cases/it-meetings/'],
    ['/ru/cases/it-meetings/index.html', '/ru/cases/it-meetings/'],
    ['/ru/cases/zoom', '/ru/cases/zoom/'],
    ['/ru/cases/zoom/index.html', '/ru/cases/zoom/'],
    ['/en/cases', '/cases/'],
    ['/en/cases/', '/cases/'],
    ['/en/cases/zoom', '/cases/zoom/'],
    ['/en/cases/zoom/', '/cases/zoom/'],
  ];
  for (const [from, to] of redirects) {
    const res = await get(from);
    assert.equal(res.status, 301, `${from} should return 301`);
    assert.equal(res.headers.get('location'), to);
  }
  for (const route of ['/ru/cases/unknown-slug/', '/ru/cases/unknown-slug']) {
    const res = await get(route);
    assert.equal(res.status, 404, `${route} should return 404`);
  }

  const enRoutes = ['/', '/cases/', ...SLUGS.map(slug => `/cases/${slug}/`)];
  const titles = new Set();
  const descriptions = new Set();
  for (const route of enRoutes) {
    const res = await get(route);
    assert.equal(res.status, 200, `GET ${route} should return 200`);
    assert.equal(res.headers.get('content-type'), 'text/html; charset=utf-8');
    const html = await res.text();
    assert.match(html, /<html lang="en">/, `Expected lang="en" on ${route}`);
    const title = extractTagAttr(html, /<title>([^<]+)<\/title>/);
    const description = extractTagAttr(html, /<meta name="description" content="([^"]+)">/);
    assert.ok(title && title.length <= 68, `EN title too long (${title?.length}) on ${route}: ${title}`);
    assert.ok(description && description.length <= 170, `EN description too long (${description?.length}) on ${route}`);
    assert.ok(!titles.has(title), `Duplicate EN title on ${route}: ${title}`);
    assert.ok(!descriptions.has(description), `Duplicate EN description on ${route}`);
    titles.add(title);
    descriptions.add(description);
  }
  assert.equal(titles.size, 18);
  assert.equal(descriptions.size, 18);

  const enHubHtml = await (await get('/cases/')).text();
  assert.equal(extractTagAttr(enHubHtml, /<link rel="canonical" href="([^"]+)">/), `${ORIGIN}/cases/`);
  assert.match(enHubHtml, /hreflang="ru" href="https:\/\/getpisa\.app\/ru\/cases\/"/);
  assert.match(enHubHtml, /hreflang="en" href="https:\/\/getpisa\.app\/cases\/"/);
  assert.match(enHubHtml, /data-analytics-lang="ru"/);
  assert.doesNotMatch(enHubHtml, /&#8209;|\u2011/);
  const hubLd = parseJsonLd(enHubHtml);
  const hubColl = (hubLd['@graph'] ?? []).find(node => node['@type'] === 'CollectionPage');
  assert.equal(hubColl?.inLanguage, 'en');
  assert.equal(hubColl?.mainEntity?.itemListElement?.length, 16);

  const expectedIds = ['all', 'it', 'management', 'ai', 'business', 'calls'];
  const buttonFilters = [...enHubHtml.matchAll(/class="hub-filter"[^>]*data-filter="([^"]+)"/g)].map(m => m[1]);
  assert.deepEqual(buttonFilters, expectedIds);

  for (const slug of SLUGS) {
    const route = `/cases/${slug}/`;
    const html = await (await get(route)).text();
    assert.equal(extractTagAttr(html, /<link rel="canonical" href="([^"]+)">/), `${ORIGIN}${route}`);
    assert.match(html, new RegExp(`hreflang="ru" href="${ORIGIN}/ru/cases/${slug}/"`));
    assert.match(html, new RegExp(`hreflang="en" href="${ORIGIN}/cases/${slug}/"`));
    assert.doesNotMatch(html, /&#8209;|\u2011/, `Unexpected &#8209; or U+2011 in ${route}`);
    const stripped = html.replace(/Русская версия|Русский/g, '');
    assert.doesNotMatch(stripped, /[А-Яа-яЁё]/, `Unexpected Cyrillic text in ${route}`);
    const shots = html.match(/<figure class="case-shot(?:\s+case-shot-dark)?">/g) ?? [];
    assert.equal(shots.length, 2, `Expected 2 screenshots on ${route}`);
    assert.match(html, /href="\/assets\/en\/[^"]+\.png"/, `Expected /assets/en/ screenshots on ${route}`);
    assert.match(html, /<a class="text-link mcp-doc-link"[^>]*><span class="mcp-doc-label">All MCP tools<\/span>/);
    const ld = parseJsonLd(html);
    const byType = new Map((ld['@graph'] ?? []).map(node => [node['@type'], node]));
    assert.equal(byType.get('TechArticle')?.inLanguage, 'en');
    assert.equal(byType.get('FAQPage')?.mainEntity?.length, 4);
  }

  // EN local-vs-cloud-transcription renders 3-column comparison table
  const enCompHtml = await (await get('/cases/local-vs-cloud-transcription/')).text();
  assert.match(enCompHtml, /<table class="comparison-table">[\s\S]*?<th>Criterion<\/th>/);

  // Every EN case + hub has a unique 1200x630 PNG OG card served with exact Content-Length
  assert.deepEqual(CASE_OG_CARDS_EN.map(card => card.slug), ['cases', ...SLUGS]);
  const enOgUrls = new Set();
  for (const [route, expectedOg] of [
    ['/cases/', `${ORIGIN}/assets/og/en/cases.png`],
    ...SLUGS.map(slug => [`/cases/${slug}/`, `${ORIGIN}/assets/og/en/${slug}.png`]),
  ]) {
    const html = await (await get(route)).text();
    assert.equal(extractTagAttr(html, /<meta property="og:image" content="([^"]+)">/), expectedOg, `Unexpected EN og:image on ${route}`);
    assert.equal(extractTagAttr(html, /<meta name="twitter:image" content="([^"]+)">/), expectedOg, `Unexpected EN twitter:image on ${route}`);
    assert.equal(extractTagAttr(html, /<meta property="og:image:width" content="([^"]+)">/), '1200');
    assert.equal(extractTagAttr(html, /<meta property="og:image:height" content="([^"]+)">/), '630');
    enOgUrls.add(expectedOg);
    const assetPath = new URL(expectedOg).pathname;
    const imgGet = await get(assetPath, 'GET');
    assert.equal(imgGet.status, 200, `GET ${assetPath} should return 200`);
    assert.equal(imgGet.headers.get('content-type'), 'image/png');
    const bytes = new Uint8Array(await imgGet.arrayBuffer());
    assert.equal(imgGet.headers.get('content-length'), String(bytes.byteLength));
    assert.deepEqual([...bytes.slice(0, 8)], [137, 80, 78, 71, 13, 10, 26, 10]);
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    assert.equal(view.getUint32(16), 1200, `Expected 1200w for ${assetPath}`);
    assert.equal(view.getUint32(20), 630, `Expected 630h for ${assetPath}`);
    const imgHead = await get(assetPath, 'HEAD');
    assert.equal(imgHead.status, 200);
    assert.equal(imgHead.headers.get('content-length'), String(bytes.byteLength));
    assert.equal((await imgHead.arrayBuffer()).byteLength, 0);
  }
  assert.equal(enOgUrls.size, 17);
});
