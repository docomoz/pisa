import { test } from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPairSync } from 'node:crypto';
import { createServer } from 'node:http';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { runInNewContext } from 'node:vm';
import worker from '../dist/server/index.js';
import { createGa, EVENTS, keyOf, normalizePropertyId, rowsOf, shape } from '../scripts/ga.mjs';
import { createStatsHandler } from '../scripts/stats-server.mjs';
import { createRequestHandler } from '../scripts/serve.mjs';

const basic = (user, pass) => `Basic ${Buffer.from(`${user}:${pass}`).toString('base64')}`;

async function withServer(handler, fn) {
  const server = createServer(handler);
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  try {
    await fn(`http://127.0.0.1:${port}`);
  } finally {
    await new Promise(resolve => server.close(resolve));
  }
}

test('normalizePropertyId and keyOf parse GA4 property IDs and period keys accurately', () => {
  assert.equal(normalizePropertyId('123456789'), '123456789');
  assert.equal(normalizePropertyId('properties/987654321'), '987654321');
  assert.equal(normalizePropertyId('G-JJWQ3RTDKW'), '');
  assert.equal(normalizePropertyId(''), '');

  assert.equal(keyOf.date('20261218'), '2026-12-18');
  assert.equal(keyOf.yearMonth('202612'), '2026-12');
  assert.equal(keyOf.isoYearIsoWeek('202651'), '2026-12-14');
  assert.equal(keyOf.isoYearIsoWeek('202601'), '2025-12-29');
});

test('shape joins traffic, events, normalized pages, filtered campaigns, and hourly events', () => {
  const shaped = shape({
    days: [{ date: '20261218', activeUsers: 42, newUsers: 30, sessions: 55, screenPageViews: 110, engagedSessions: 38, averageSessionDuration: 94.6 }],
    dayEvents: [
      { date: '20261218', eventName: 'download_click', eventCount: 9, activeUsers: 6 },
      { date: '20261218', eventName: 'copy_site_link', eventCount: 4, activeUsers: 4 },
    ],
    weeks: [{ isoYearIsoWeek: '202651', activeUsers: 180, newUsers: 140, sessions: 220, screenPageViews: 490, engagedSessions: 155, averageSessionDuration: 102.2 }],
    weekEvents: [{ isoYearIsoWeek: '202651', eventName: 'download_click', eventCount: 31, activeUsers: 22 }],
    months: [{ yearMonth: '202612', activeUsers: 420, newUsers: 350, sessions: 510, screenPageViews: 1120, engagedSessions: 340, averageSessionDuration: 98.1 }],
    monthEvents: [{ yearMonth: '202612', eventName: 'mcp_guide_click', eventCount: 25, activeUsers: 19 }],
    hours: [{ hour: '14', activeUsers: 11, screenPageViews: 24 }],
    hourEvents: [{ hour: '14', eventName: 'download_click', eventCount: 3 }],
    sources: [{ dateRange: 'today', sessionSourceMedium: 't.me / referral', sessions: 22, activeUsers: 18 }],
    campaigns: [
      { dateRange: 'today', sessionCampaignName: '(direct)', sessions: 12, activeUsers: 10 },
      { dateRange: 'today', sessionCampaignName: 'habr_launch', sessions: 8, activeUsers: 7 },
    ],
    pages: [
      { dateRange: 'today', pagePath: '/cases/zoom', screenPageViews: 5, activeUsers: 4 },
      { dateRange: 'today', pagePath: '/cases/zoom/?utm_source=tg', screenPageViews: 7, activeUsers: 6 },
      { dateRange: 'today', pagePath: '/index.html', screenPageViews: 30, activeUsers: 20 },
      { dateRange: 'today', pagePath: '/en', screenPageViews: 4, activeUsers: 3 },
      { dateRange: 'today', pagePath: '/en/index.html', screenPageViews: 6, activeUsers: 5 },
      { dateRange: 'today', pagePath: '/en/privacy', screenPageViews: 2, activeUsers: 2 },
      { dateRange: 'today', pagePath: '/en/cases', screenPageViews: 3, activeUsers: 2 },
      { dateRange: 'today', pagePath: '/en/cases/zoom/index.html', screenPageViews: 4, activeUsers: 3 },
      { dateRange: 'today', pagePath: '/ru', screenPageViews: 5, activeUsers: 4 },
      { dateRange: 'today', pagePath: '/ru/cases/zoom', screenPageViews: 2, activeUsers: 2 },
    ],
    events: [
      { dateRange: 'today', eventName: 'download_click', eventCount: 9, activeUsers: 6 },
      { dateRange: 'today', eventName: 'language_switch', eventCount: 3, activeUsers: 3 },
    ],
    macDownloads: [{ dateRange: 'today', activeUsers: 5, eventCount: 5 }],
    mobileCopies: [{ dateRange: 'today', activeUsers: 3, eventCount: 3 }],
    os: [{ dateRange: 'today', operatingSystem: 'Macintosh', activeUsers: 28, sessions: 34 }],
    browsers: [{ dateRange: 'today', browser: 'Safari', activeUsers: 22 }],
    devices: [{ dateRange: 'today', deviceCategory: 'desktop', activeUsers: 30 }],
    countries: [{ dateRange: 'today', countryId: 'RU', country: 'Russia', activeUsers: 36 }],
    cities: [{ dateRange: 'today', countryId: 'RU', country: 'Russia', region: 'Moscow', city: 'Moscow', activeUsers: 20 }],
    realtime: 3,
  });

  assert.equal(shaped.days[0].key, '2026-12-18');
  assert.equal(shaped.days[0].averageSessionDuration, 95);
  assert.equal(shaped.days[0].events.download_click, 9);
  assert.equal(shaped.days[0].eventUsers.download_click, 6);
  assert.equal(shaped.days[0].events.copy_site_link, 4);
  assert.deepEqual(shaped.macDownloads.today, { activeUsers: 5, eventCount: 5 });
  assert.deepEqual(shaped.macDownloads.week, { activeUsers: 0, eventCount: 0 });
  assert.deepEqual(shaped.mobileCopies.today, { activeUsers: 3, eventCount: 3 });
  assert.equal(shaped.hours.length, 24);
  assert.equal(shaped.hours[14].activeUsers, 11);
  assert.equal(shaped.hours[14].events.download_click, 3);
  assert.deepEqual(shaped.campaigns.today, [{ name: 'habr_launch', sessions: 8, activeUsers: 7 }]);
  assert.deepEqual(shaped.pages.today, [
    { path: '/', views: 30, activeUsers: 20 },
    { path: '/cases/zoom/', views: 12, activeUsers: 6 },
    { path: '/en/', views: 10, activeUsers: 5 },
    { path: '/ru/', views: 5, activeUsers: 4 },
    { path: '/en/cases/zoom/', views: 4, activeUsers: 3 },
    { path: '/en/cases/', views: 3, activeUsers: 2 },
    { path: '/en/privacy/', views: 2, activeUsers: 2 },
    { path: '/ru/cases/zoom/', views: 2, activeUsers: 2 },
  ]);
  assert.ok(EVENTS.includes('language_switch'));
  assert.equal(shaped.events.today.find(e => e.name === 'language_switch')?.count, 3);
  assert.equal(shaped.realtime, 3);
});

test('createGa signs RS256 JWT, caches snapshot, degrades on geo failure, and caches breakdowns', async () => {
  const dir = await mkdtemp(path.join(tmpdir(), 'pisa-ga-test-'));
  const keyFile = path.join(dir, 'sa.json');
  const { privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
  await writeFile(keyFile, JSON.stringify({
    client_email: 'stats@pisa-test.iam.gserviceaccount.com',
    private_key: privateKey.export({ type: 'pkcs8', format: 'pem' }),
  }));

  let clock = Date.UTC(2026, 11, 18, 9, 0, 0);
  let tokenCalls = 0;
  let reportCalls = 0;
  let failAll = false;
  let failGeo = true;

  const mockReport = (dims, mets, rows, extra = {}) => ({
    dimensionHeaders: dims.map(name => ({ name })),
    metricHeaders: mets.map(name => ({ name })),
    rows: rows.map(([dVals, mVals]) => ({
      dimensionValues: dVals.map(value => ({ value: String(value) })),
      metricValues: mVals.map(value => ({ value: String(value) })),
    })),
    ...extra,
  });

  const fetchImpl = async (url, init) => {
    if (url.includes('oauth2.googleapis.com/token')) {
      tokenCalls++;
      const assertion = new URLSearchParams(init.body).get('assertion');
      assert.equal(assertion.split('.').length, 3);
      return new Response(JSON.stringify({ access_token: 'tok-123', expires_in: 3600 }), { status: 200 });
    }
    reportCalls++;
    assert.equal(init.headers.authorization, 'Bearer tok-123');
    if (failAll) return new Response(JSON.stringify({ error: { message: 'Quota exceeded' } }), { status: 429 });
    if (url.endsWith(':runRealtimeReport')) {
      return new Response(JSON.stringify(mockReport([], ['activeUsers'], [[[], [4]]])), { status: 200 });
    }
    const body = JSON.parse(init.body);
    const dimNames = (body.dimensions || []).map(d => d.name);
    if (failGeo && (dimNames.includes('countryId') || dimNames.includes('city'))) {
      return new Response(JSON.stringify({ error: { message: 'Geo temporarily down' } }), { status: 503 });
    }
    if (dimNames[0] === 'date' && dimNames.length === 1) {
      return new Response(JSON.stringify(mockReport(['date'], ['activeUsers', 'newUsers', 'sessions', 'screenPageViews', 'engagedSessions', 'averageSessionDuration'], [[['20261218'], [12, 9, 15, 33, 11, 80]]])), { status: 200 });
    }
    if (dimNames.includes('countryId') && !dimNames.includes('city')) {
      return new Response(JSON.stringify(mockReport(['countryId', 'country'], ['activeUsers'], [[['RU', 'Russia'], [12]]], { metadata: { subjectToThresholding: true } })), { status: 200 });
    }
    const andExprs = body.dimensionFilter?.andGroup?.expressions || [];
    const isMacDl = andExprs.some(e => e.filter?.fieldName === 'operatingSystem' && e.filter?.stringFilter?.value === 'Macintosh');
    const isMobCopy = andExprs.some(e => e.filter?.fieldName === 'deviceCategory' && e.filter?.stringFilter?.value === 'mobile');
    if (isMacDl) {
      const multi = (body.dateRanges || []).length > 1;
      const rows = multi ? [[['month'], [1, 2]]] : [[[], [1, 2]]];
      const dims = multi ? ['dateRange'] : [];
      return new Response(JSON.stringify(mockReport(dims, ['eventCount', 'activeUsers'], rows.map(([d, [u, c]]) => [d, [c, u]]))), { status: 200 });
    }
    if (isMobCopy) {
      const multi = (body.dateRanges || []).length > 1;
      const rows = multi ? [[['month'], [2, 3]]] : [[[], [2, 3]]];
      const dims = multi ? ['dateRange'] : [];
      return new Response(JSON.stringify(mockReport(dims, ['eventCount', 'activeUsers'], rows.map(([d, [u, c]]) => [d, [c, u]]))), { status: 200 });
    }
    return new Response(JSON.stringify(mockReport(dimNames, (body.metrics || []).map(m => m.name), [])), { status: 200 });
  };

  try {
    const ga = createGa({ property: 'properties/11223344', keyFile, fetchImpl, now: () => clock });
    const first = await ga.snapshot();
    assert.equal(tokenCalls, 1);
    assert.equal(first.realtime, 4);
    assert.equal(first.days[0].activeUsers, 12);
    assert.equal(first.geoError, 'География временно недоступна');
    assert.deepEqual(first.macDownloads.month, { activeUsers: 1, eventCount: 2 });
    assert.deepEqual(first.macDownloads.today, { activeUsers: 0, eventCount: 0 });
    assert.deepEqual(first.mobileCopies.month, { activeUsers: 2, eventCount: 3 });

    // Cached for 10 minutes
    const callsAfterFirst = reportCalls;
    clock += 5 * 60e3;
    const second = await ga.snapshot();
    assert.equal(reportCalls, callsAfterFirst);
    assert.equal(second.days[0].activeUsers, 12);

    // After 10 minutes, failure preserves old data and sets error
    failAll = true;
    clock += 6 * 60e3;
    const third = await ga.snapshot();
    assert.match(third.error, /Quota exceeded/);
    assert.equal(third.days[0].activeUsers, 12);

    // Breakdown works and caches per span
    failAll = false;
    failGeo = false;
    const bd1 = await ga.breakdown('2026-12-01', '2026-12-07');
    assert.equal(bd1.geoError, null);
    assert.equal(bd1.geoThresholded, true);
    assert.deepEqual(bd1.countries, [{ code: 'RU', name: 'Russia', activeUsers: 12 }]);
    assert.deepEqual(bd1.macDownloads, { activeUsers: 1, eventCount: 2 });
    assert.deepEqual(bd1.mobileCopies, { activeUsers: 2, eventCount: 3 });
    const callsAfterBd = reportCalls;
    await ga.breakdown('2026-12-01', '2026-12-07');
    assert.equal(reportCalls, callsAfterBd);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test('stats routes enforce Basic Auth, rate limiting, security headers, and strict date validation', async () => {
  let clock = Date.UTC(2026, 11, 18, 10, 0, 0);
  const mockGa = {
    async snapshot() { return { updated: clock, days: [], weeks: [], months: [], hours: [], realtime: 2 }; },
    async breakdown(start, end) {
      if (start === '2026-11-02') throw new Error('GA upstream error');
      return { sources: [{ name: 'google / organic', sessions: 5, activeUsers: 4 }], campaigns: [], pages: [], events: [], os: [], browsers: [], devices: [], countries: [], cities: [], geoError: null, geoThresholded: false, range: `${start}/${end}` };
    },
  };

  // Without password: 503
  await withServer(createRequestHandler({
    statsHandler: createStatsHandler({ ga: mockGa, password: '', now: () => clock }),
  }), async baseUrl => {
    const res = await fetch(`${baseUrl}/stats`);
    assert.equal(res.status, 503);
    assert.equal(res.headers.get('cache-control'), 'no-store');
    assert.equal(res.headers.get('x-robots-tag'), 'noindex, nofollow');
    assert.equal(res.headers.get('x-frame-options'), 'DENY');
  });

  // With password
  const statsHandler = createStatsHandler({ ga: mockGa, user: 'pisa', password: 'secret-pass', now: () => clock });
  await withServer(createRequestHandler({ statsHandler }), async baseUrl => {
    const unauth = await fetch(`${baseUrl}/stats`, { redirect: 'manual' });
    assert.equal(unauth.status, 401);
    assert.equal(unauth.headers.get('www-authenticate'), 'Basic realm="Pisa stats", charset="UTF-8"');

    // Redirect /stats -> /stats/ when authenticated
    const redir = await fetch(`${baseUrl}/stats`, {
      redirect: 'manual',
      headers: { Authorization: basic('pisa', 'secret-pass') },
    });
    assert.equal(redir.status, 301);
    assert.equal(redir.headers.get('location'), '/stats/');

    // HTML page serves inlined Natural Earth world map and CSP
    const page = await fetch(`${baseUrl}/stats/`, { headers: { Authorization: basic('pisa', 'secret-pass') } });
    assert.equal(page.status, 200);
    assert.match(page.headers.get('content-type'), /^text\/html/);
    assert.match(page.headers.get('content-security-policy'), /default-src 'none'/);
    const html = await page.text();
    assert.equal(page.headers.get('content-length'), String(Buffer.byteLength(html)));
    assert.doesNotMatch(html, /__WORLD_DATA__/);
    assert.match(html, /"code":"RU"/);

    // Inline script parses cleanly as valid JS
    const scriptMatches = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)];
    assert.equal(scriptMatches.length, 2);
    for (const [, code] of scriptMatches) {
      assert.doesNotThrow(() => new Function(code));
    }

    // HEAD /stats/ returns exact Content-Length and empty body
    const head = await fetch(`${baseUrl}/stats/`, {
      method: 'HEAD',
      headers: { Authorization: basic('pisa', 'secret-pass') },
    });
    assert.equal(head.status, 200);
    assert.equal(head.headers.get('content-length'), String(Buffer.byteLength(html)));
    assert.equal((await head.arrayBuffer()).byteLength, 0);

    // JSON endpoints
    const gaRes = await fetch(`${baseUrl}/stats/ga.json`, { headers: { Authorization: basic('pisa', 'secret-pass') } });
    assert.equal(gaRes.status, 200);
    assert.equal((await gaRes.json()).realtime, 2);

    const bdOk = await fetch(`${baseUrl}/stats/ga-breakdown.json?start=2026-12-01&end=2026-12-07`, {
      headers: { Authorization: basic('pisa', 'secret-pass') },
    });
    assert.equal(bdOk.status, 200);
    assert.equal((await bdOk.json()).range, '2026-12-01/2026-12-07');

    for (const badQuery of ['?start=2026-12-10&end=2026-12-01', '?start=2026-02-31&end=2026-03-01', '?start=bad&end=2026-12-01']) {
      const bad = await fetch(`${baseUrl}/stats/ga-breakdown.json${badQuery}`, {
        headers: { Authorization: basic('pisa', 'secret-pass') },
      });
      assert.equal(bad.status, 400, `Expected 400 for ${badQuery}`);
    }

    const bdFail = await fetch(`${baseUrl}/stats/ga-breakdown.json?start=2026-11-02&end=2026-11-05`, {
      headers: { Authorization: basic('pisa', 'secret-pass') },
    });
    assert.equal(bdFail.status, 502);

    const methodNotAllowed = await fetch(`${baseUrl}/stats/`, {
      method: 'POST',
      headers: { Authorization: basic('pisa', 'secret-pass') },
    });
    assert.equal(methodNotAllowed.status, 405);

    const notFound = await fetch(`${baseUrl}/stats/nope`, {
      headers: { Authorization: basic('pisa', 'secret-pass') },
    });
    assert.equal(notFound.status, 404);

    // Brute-force lockout after 10 wrong attempts on one IP
    for (let i = 0; i < 10; i++) {
      const wrong = await fetch(`${baseUrl}/stats/`, {
        headers: { Authorization: basic('pisa', 'wrong'), 'X-Pisa-Client-IP': '198.51.100.10' },
      });
      assert.equal(wrong.status, 401);
    }
    const locked = await fetch(`${baseUrl}/stats/`, {
      headers: { Authorization: basic('pisa', 'secret-pass'), 'X-Pisa-Client-IP': '198.51.100.10' },
    });
    assert.equal(locked.status, 429);

    // Different IP is unaffected
    const otherIp = await fetch(`${baseUrl}/stats/ga.json`, {
      headers: { Authorization: basic('pisa', 'secret-pass'), 'X-Pisa-Client-IP': '198.51.100.11' },
    });
    assert.equal(otherIp.status, 200);

    // Window expires after 15 minutes
    clock += 15 * 60e3 + 1;
    const unlocked = await fetch(`${baseUrl}/stats/ga.json`, {
      headers: { Authorization: basic('pisa', 'secret-pass'), 'X-Pisa-Client-IP': '198.51.100.10' },
    });
    assert.equal(unlocked.status, 200);
  });
});

test('public Worker bundle does not include /stats routes and VPS deployment keeps stats files & env', async () => {
  for (const route of ['/stats', '/stats/', '/stats/ga.json']) {
    const res = await worker.fetch(new Request(`https://getpisa.app${route}`), {}, {});
    assert.equal(res.status, 404, `Public Worker must not serve ${route}`);
  }
  const unit = await readFile(new URL('../deploy/pisa-site.service', import.meta.url), 'utf8');
  assert.match(unit, /^EnvironmentFile=-\/etc\/pisa-site\.env$/m);
  const pkgScript = await readFile(new URL('../scripts/package-vps.mjs', import.meta.url), 'utf8');
  for (const file of ['scripts/ga.mjs', 'scripts/stats-server.mjs', 'stats/index.html', 'stats/world-110m.json']) {
    assert.ok(pkgScript.includes(file), `package-vps.mjs must include ${file}`);
  }
  assert.ok(EVENTS.includes('download_click'));
  assert.ok(EVENTS.includes('copy_site_link'));
  assert.ok(EVENTS.includes('mcp_guide_click'));
  assert.equal(rowsOf({}).length, 0);
});

test('stats UI computes Mac download and mobile link share strictly within matching cohorts', async () => {
  const html = await readFile(new URL('../stats/index.html', import.meta.url), 'utf8');
  const script = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)][1][1];
  // Extract pure helper block up to State comment (avoids DOM side effects) and kpiGrid
  const beforeState = script.slice(0, script.indexOf('// State'));
  const kpiStart = script.indexOf('function kpiGrid(');
  const kpiEnd = script.indexOf('// SVG stacked bar chart');
  const snippet = `${beforeState}\n${script.slice(kpiStart, kpiEnd)}\nthis.kpiGrid = kpiGrid;`;
  const ctx = { Intl, Date, Math, Number, String, Object, Array, Map, Set, Boolean };
  runInNewContext(snippet, ctx);

  // 100 visitors total: 10 Mac, 90 non-Mac (40 mobile).
  // 3 unique download clickers overall (1 Mac + 2 Linux) -> Mac share MUST be 10% (1/10), NOT 30%!
  // 5 unique copy_site_link overall (2 mobile + 3 desktop) -> Mobile share MUST be 5% (2/40), NOT 12.5%!
  const row = {
    key: '2026-12',
    activeUsers: 100,
    newUsers: 80,
    sessions: 120,
    screenPageViews: 200,
    engagedSessions: 60,
    averageSessionDuration: 90,
    events: { download_click: 5, copy_site_link: 6 },
    eventUsers: { download_click: 3, copy_site_link: 5 },
  };
  const bd = {
    os: [{ name: 'Macintosh', activeUsers: 10 }, { name: 'Linux', activeUsers: 50 }, { name: 'iOS', activeUsers: 40 }],
    devices: [{ name: 'desktop', activeUsers: 60 }, { name: 'mobile', activeUsers: 40 }],
    events: [
      { name: 'download_click', count: 5, activeUsers: 3 },
      { name: 'copy_site_link', count: 6, activeUsers: 5 },
    ],
    macDownloads: { activeUsers: 1, eventCount: 1 },
    mobileCopies: { activeUsers: 2, eventCount: 2 },
  };

  const rendered = ctx.kpiGrid(row, null, '', bd);
  assert.match(rendered, /10% Mac \(1\/10\) · 3% всех/);
  assert.doesNotMatch(rendered, /30% Mac/);
  assert.match(rendered, /5% моб\. \(2\/40\)/);
  assert.doesNotMatch(rendered, /12,5%/);

  // Without cohort breakdown (e.g. old cache or missing optional report), never divide all-OS clickers by Mac visitors
  const withoutCohort = ctx.kpiGrid(row, null, '', { ...bd, macDownloads: null, mobileCopies: null });
  assert.doesNotMatch(withoutCohort, /30% Mac/);
  assert.match(withoutCohort, /кликали: 3% \(3 чел\.\)/);
});
