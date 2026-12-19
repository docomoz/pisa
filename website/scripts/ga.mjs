// Site traffic and product events from Google Analytics 4 for getpisa.app/stats.
// Reads GA4 Data API v1beta using a service account JSON key (GA_KEY_FILE) for property GA_PROPERTY.
// Responses stay in memory for 10 minutes; if Google fails, the last good snapshot is kept alongside the error.
import { createSign } from 'node:crypto';
import { readFile } from 'node:fs/promises';

const TOKEN_URL = 'https://oauth2.googleapis.com/token';
const API = 'https://analyticsdata.googleapis.com/v1beta';
const SCOPE = 'https://www.googleapis.com/auth/analytics.readonly';
const FRESH_MS = 10 * 60e3;
const RETRY_ON_ERROR_MS = 60e3;
const TIMEOUT_MS = 10000;
const DAY = 24 * 3600e3;

// Tracked site events (website/dist/analytics.js)
export const EVENTS = [
  'download_click',
  'copy_site_link',
  'copy_install_command',
  'homebrew_spoiler_open',
  'mcp_guide_click',
  'copy_mcp_command',
  'copy_prompt',
  'demo_video_interaction',
  'tab_select',
  'cases_filter_select',
  'github_click',
  'install_guide_click',
  'contact_click',
  'language_switch',
];

const TRAFFIC = [
  { name: 'activeUsers' },
  { name: 'newUsers' },
  { name: 'sessions' },
  { name: 'screenPageViews' },
  { name: 'engagedSessions' },
  { name: 'averageSessionDuration' },
];

export const DOWNLOAD_EVENTS = ['download_click'];
const onlyOurEvents = { filter: { fieldName: 'eventName', inListFilter: { values: EVENTS } } };
const macDownloadFilter = {
  andGroup: {
    expressions: [
      { filter: { fieldName: 'eventName', inListFilter: { values: DOWNLOAD_EVENTS } } },
      { filter: { fieldName: 'operatingSystem', stringFilter: { value: 'Macintosh' } } },
    ],
  },
};
const mobileCopyFilter = {
  andGroup: {
    expressions: [
      { filter: { fieldName: 'eventName', inListFilter: { values: ['copy_site_link'] } } },
      { filter: { fieldName: 'deviceCategory', stringFilter: { value: 'mobile' } } },
    ],
  },
};
const range = (startDate, endDate = 'today') => [{ startDate, endDate }];
// getpisa.app launched in November 2026
const LAUNCH = '2026-11-01';

const EVENT_METRICS = [{ name: 'eventCount' }, { name: 'activeUsers' }];

const REPORTS = {
  days: { dateRanges: range('89daysAgo'), dimensions: [{ name: 'date' }], metrics: TRAFFIC },
  dayEvents: { dateRanges: range('89daysAgo'), dimensions: [{ name: 'date' }, { name: 'eventName' }], metrics: EVENT_METRICS, dimensionFilter: onlyOurEvents },
  weeks: { dateRanges: range('182daysAgo'), dimensions: [{ name: 'isoYearIsoWeek' }], metrics: TRAFFIC },
  weekEvents: { dateRanges: range('182daysAgo'), dimensions: [{ name: 'isoYearIsoWeek' }, { name: 'eventName' }], metrics: EVENT_METRICS, dimensionFilter: onlyOurEvents },
  months: { dateRanges: range(LAUNCH), dimensions: [{ name: 'yearMonth' }], metrics: TRAFFIC },
  monthEvents: { dateRanges: range(LAUNCH), dimensions: [{ name: 'yearMonth' }, { name: 'eventName' }], metrics: EVENT_METRICS, dimensionFilter: onlyOurEvents },
  hours: { dateRanges: range('today'), dimensions: [{ name: 'hour' }], metrics: [{ name: 'activeUsers' }, { name: 'screenPageViews' }] },
  hourEvents: { dateRanges: range('today'), dimensions: [{ name: 'hour' }, { name: 'eventName' }], metrics: [{ name: 'eventCount' }], dimensionFilter: onlyOurEvents },
};

const PERIODS = ['today', 'week', 'month'];
const TOP = {
  sources: 15,
  campaigns: 10,
  pages: 25,
  events: 20,
  os: 8,
  browsers: 8,
  devices: 3,
  countries: 300,
  cities: 50,
};

const IGNORED_CAMPAIGNS = new Set(['', '(not set)', '(direct)', '(organic)', '(referral)', '(none)', '(cross-network)']);

const b64url = (v) => Buffer.from(typeof v === 'string' ? v : JSON.stringify(v)).toString('base64url');

async function post(fetchImpl, url, body, headers = {}) {
  const res = await fetchImpl(url, { method: 'POST', headers, body, signal: AbortSignal.timeout(TIMEOUT_MS) });
  const json = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(json.error?.message || json.error_description || json.error || `HTTP ${res.status}`);
  return json;
}

export function rowsOf(report) {
  const dims = (report?.dimensionHeaders || []).map((h) => h.name);
  const mets = (report?.metricHeaders || []).map((h) => h.name);
  return (report?.rows || []).map((r) => ({
    ...Object.fromEntries(dims.map((d, i) => [d, r.dimensionValues[i].value])),
    ...Object.fromEntries(mets.map((m, i) => [m, Number(r.metricValues[i].value)])),
  }));
}

export function mskDateString(t) {
  return new Date(t + 3 * 3600e3).toISOString().slice(0, 10);
}

export function breakdowns(t) {
  const today = mskDateString(t);
  const d = new Date(today + 'T00:00:00Z');
  const monday = new Date(d - ((d.getUTCDay() + 6) % 7) * DAY).toISOString().slice(0, 10);
  const dateRanges = [
    { name: 'today', startDate: today, endDate: today },
    { name: 'week', startDate: monday, endDate: today },
    { name: 'month', startDate: today.slice(0, 8) + '01', endDate: today },
  ];
  return breakdownReports(dateRanges);
}

function breakdownReports(dateRanges) {
  const by = (metric) => [{ metric: { metricName: metric }, desc: true }];
  return {
    sources: { dateRanges, dimensions: [{ name: 'sessionSourceMedium' }], metrics: [{ name: 'sessions' }, { name: 'activeUsers' }], limit: 200, orderBys: by('sessions') },
    campaigns: { dateRanges, dimensions: [{ name: 'sessionCampaignName' }], metrics: [{ name: 'sessions' }, { name: 'activeUsers' }], limit: 100, orderBys: by('sessions') },
    pages: { dateRanges, dimensions: [{ name: 'pagePath' }], metrics: [{ name: 'screenPageViews' }, { name: 'activeUsers' }], limit: 200, orderBys: by('screenPageViews') },
    events: { dateRanges, dimensions: [{ name: 'eventName' }], metrics: [{ name: 'eventCount' }, { name: 'activeUsers' }], dimensionFilter: onlyOurEvents, limit: 50, orderBys: by('eventCount') },
    macDownloads: { dateRanges, metrics: EVENT_METRICS, dimensionFilter: macDownloadFilter },
    mobileCopies: { dateRanges, metrics: EVENT_METRICS, dimensionFilter: mobileCopyFilter },
    os: { dateRanges, dimensions: [{ name: 'operatingSystem' }], metrics: [{ name: 'activeUsers' }, { name: 'sessions' }], limit: 50, orderBys: by('activeUsers') },
    browsers: { dateRanges, dimensions: [{ name: 'browser' }], metrics: [{ name: 'activeUsers' }], limit: 100, orderBys: by('activeUsers') },
    devices: { dateRanges, dimensions: [{ name: 'deviceCategory' }], metrics: [{ name: 'activeUsers' }], orderBys: by('activeUsers') },
    countries: { dateRanges, dimensions: [{ name: 'countryId' }, { name: 'country' }], metrics: [{ name: 'activeUsers' }], limit: 1000, orderBys: by('activeUsers') },
    cities: { dateRanges, dimensions: [{ name: 'countryId' }, { name: 'country' }, { name: 'region' }, { name: 'city' }], metrics: [{ name: 'activeUsers' }], limit: 10000, orderBys: by('activeUsers') },
  };
}

function normalizePath(rawPath) {
  const clean = String(rawPath || '/').split('?')[0].split('#')[0] || '/';
  if (clean === '/index.html') return '/';
  if (clean === '/privacy' || clean === '/privacy/index.html') return '/privacy/';
  if (clean === '/ru' || clean === '/ru/index.html') return '/ru/';
  if (clean === '/ru/privacy' || clean === '/ru/privacy/index.html') return '/ru/privacy/';
  if (clean === '/ru/cases' || clean === '/ru/cases/index.html') return '/ru/cases/';
  const ruCaseMatch = clean.match(/^\/ru\/cases\/([^/]+?)(?:\/index\.html)?\/?$/);
  if (ruCaseMatch) return `/ru/cases/${ruCaseMatch[1]}/`;
  if (clean === '/en' || clean === '/en/index.html') return '/en/';
  if (clean === '/en/privacy' || clean === '/en/privacy/index.html') return '/en/privacy/';
  if (clean === '/en/cases' || clean === '/en/cases/index.html') return '/en/cases/';
  const enCaseMatch = clean.match(/^\/en\/cases\/([^/]+?)(?:\/index\.html)?\/?$/);
  if (enCaseMatch) return `/en/cases/${enCaseMatch[1]}/`;
  if (clean === '/cases' || clean === '/cases/index.html') return '/cases/';
  const caseMatch = clean.match(/^\/cases\/([^/]+?)(?:\/index\.html)?\/?$/);
  if (caseMatch) return `/cases/${caseMatch[1]}/`;
  return clean;
}

const PICK = {
  sources: (x) => ({ name: x.sessionSourceMedium, sessions: x.sessions, activeUsers: x.activeUsers }),
  campaigns: (x) => ({ name: x.sessionCampaignName, sessions: x.sessions, activeUsers: x.activeUsers }),
  pages: (x) => ({ path: normalizePath(x.pagePath), views: x.screenPageViews, activeUsers: x.activeUsers }),
  events: (x) => ({ name: x.eventName, count: x.eventCount, activeUsers: x.activeUsers }),
  os: (x) => ({ name: x.operatingSystem, activeUsers: x.activeUsers, sessions: x.sessions }),
  browsers: (x) => ({ name: x.browser, activeUsers: x.activeUsers }),
  devices: (x) => ({ name: x.deviceCategory, activeUsers: x.activeUsers }),
  countries: (x) => ({ code: x.countryId, name: x.country, activeUsers: x.activeUsers }),
  cities: (x) => ({ code: x.countryId, country: x.country, region: x.region, name: x.city, activeUsers: x.activeUsers }),
};

function mergeNormalizedPages(items) {
  const byPath = new Map();
  for (const item of items) {
    const existing = byPath.get(item.path);
    if (existing) {
      existing.views += item.views;
      existing.activeUsers = Math.max(existing.activeUsers, item.activeUsers);
    } else {
      byPath.set(item.path, { ...item });
    }
  }
  return [...byPath.values()].sort((a, b) => b.views - a.views || b.activeUsers - a.activeUsers);
}

function perPeriod(rows, kind, periods = PERIODS) {
  return Object.fromEntries(periods.map((p) => {
    let list = (rows ?? [])
      .filter((r) => (r.dateRange ?? p) === p)
      .filter((r) => (r.sessions ?? r.screenPageViews ?? r.eventCount ?? r.activeUsers ?? 0) > 0);
    if (kind === 'campaigns') {
      list = list.filter((r) => !IGNORED_CAMPAIGNS.has(String(r.sessionCampaignName || '').trim().toLowerCase()));
    }
    let mapped = list.map(PICK[kind]);
    if (kind === 'pages') mapped = mergeNormalizedPages(mapped);
    return [p, mapped.slice(0, TOP[kind])];
  }));
}

function cohortPerPeriod(rows, periods = PERIODS) {
  return Object.fromEntries(periods.map((p) => {
    const match = (rows ?? []).find((r) => (r.dateRange ?? p) === p);
    return [p, { activeUsers: match?.activeUsers ?? 0, eventCount: match?.eventCount ?? 0 }];
  }));
}

export const keyOf = {
  date: (v) => `${v.slice(0, 4)}-${v.slice(4, 6)}-${v.slice(6, 8)}`,
  yearMonth: (v) => `${v.slice(0, 4)}-${v.slice(4, 6)}`,
  isoYearIsoWeek: (v) => {
    const jan4 = Date.UTC(Number(v.slice(0, 4)), 0, 4);
    const week1 = jan4 - ((new Date(jan4).getUTCDay() + 6) % 7) * DAY;
    return new Date(week1 + (Number(v.slice(4)) - 1) * 7 * DAY).toISOString().slice(0, 10);
  },
};

function joinEvents(traffic, events, dim) {
  const rows = new Map();
  const row = (v) => {
    const key = keyOf[dim](v);
    if (!rows.has(key)) {
      rows.set(key, {
        key,
        activeUsers: 0,
        newUsers: 0,
        sessions: 0,
        screenPageViews: 0,
        engagedSessions: 0,
        averageSessionDuration: 0,
        events: {},
        eventUsers: {},
      });
    }
    return rows.get(key);
  };
  for (const t of traffic) {
    Object.assign(row(t[dim]), {
      activeUsers: t.activeUsers,
      newUsers: t.newUsers,
      sessions: t.sessions,
      screenPageViews: t.screenPageViews,
      engagedSessions: t.engagedSessions ?? 0,
      averageSessionDuration: Math.round(t.averageSessionDuration ?? 0),
    });
  }
  for (const e of events) {
    const target = row(e[dim]);
    target.events[e.eventName] = e.eventCount;
    if (e.activeUsers != null) target.eventUsers[e.eventName] = e.activeUsers;
  }
  return [...rows.values()].sort((a, b) => (a.key < b.key ? 1 : -1));
}

export function shape(r) {
  const hourEventMap = Array.from({ length: 24 }, () => ({}));
  for (const e of r.hourEvents ?? []) {
    const h = Number(e.hour);
    if (h >= 0 && h < 24) hourEventMap[h][e.eventName] = e.eventCount;
  }
  return {
    days: joinEvents(r.days, r.dayEvents, 'date'),
    weeks: joinEvents(r.weeks, r.weekEvents, 'isoYearIsoWeek'),
    months: joinEvents(r.months, r.monthEvents, 'yearMonth'),
    hours: Array.from({ length: 24 }, (_, h) => {
      const row = (r.hours ?? []).find((x) => Number(x.hour) === h);
      return {
        activeUsers: row?.activeUsers ?? 0,
        screenPageViews: row?.screenPageViews ?? 0,
        events: hourEventMap[h],
      };
    }),
    sources: perPeriod(r.sources, 'sources'),
    campaigns: perPeriod(r.campaigns, 'campaigns'),
    pages: perPeriod(r.pages, 'pages'),
    events: perPeriod(r.events, 'events'),
    macDownloads: cohortPerPeriod(r.macDownloads),
    mobileCopies: cohortPerPeriod(r.mobileCopies),
    os: perPeriod(r.os, 'os'),
    browsers: perPeriod(r.browsers, 'browsers'),
    devices: perPeriod(r.devices, 'devices'),
    countries: perPeriod(r.countries, 'countries'),
    cities: perPeriod(r.cities, 'cities'),
    realtime: r.realtime ?? 0,
  };
}

export function normalizePropertyId(raw) {
  if (typeof raw !== 'string') return '';
  const cleaned = raw.trim().replace(/^properties\//, '');
  return /^\d+$/.test(cleaned) ? cleaned : '';
}

export function createGa({ property, keyFile, fetchImpl = fetch, now = Date.now }) {
  const propertyId = normalizePropertyId(String(property || ''));
  if (!propertyId || !keyFile) return null;

  let token = null;
  let cache = null;
  let pending = null;
  let tokenPending = null;
  const ranges = new Map();
  const rangePending = new Map();

  async function accessToken() {
    if (token && token.until > now()) return token.value;
    tokenPending ??= newToken().finally(() => { tokenPending = null; });
    return tokenPending;
  }

  async function newToken() {
    let key;
    try {
      key = JSON.parse(await readFile(keyFile, 'utf8'));
    } catch {
      throw new Error('Не удалось прочитать ключ сервисного аккаунта GA');
    }
    if (!key?.client_email || !key?.private_key) {
      throw new Error('Ключ сервисного аккаунта GA повреждён');
    }
    const iat = Math.floor(now() / 1000);
    const unsigned = `${b64url({ alg: 'RS256', typ: 'JWT' })}.${b64url({
      iss: key.client_email,
      scope: SCOPE,
      aud: TOKEN_URL,
      iat,
      exp: iat + 3600,
    })}`;
    const signature = createSign('RSA-SHA256').update(unsigned).sign(key.private_key).toString('base64url');
    const body = new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion: `${unsigned}.${signature}`,
    });
    const json = await post(fetchImpl, TOKEN_URL, body, { 'content-type': 'application/x-www-form-urlencoded' });
    token = { value: json.access_token, until: now() + (json.expires_in - 300) * 1000 };
    return token.value;
  }

  async function run(body, method = 'runReport') {
    const auth = { authorization: `Bearer ${await accessToken()}`, 'content-type': 'application/json' };
    return post(fetchImpl, `${API}/properties/${propertyId}:${method}`, JSON.stringify(body), auth);
  }

  const OPTIONAL_REPORTS = new Set(['hourEvents', 'campaigns', 'macDownloads', 'mobileCopies']);
  const GEO_REPORTS = new Set(['countries', 'cities']);
  const COHORT_REPORTS = new Set(['macDownloads', 'mobileCopies']);

  async function load() {
    const all = { ...REPORTS, ...breakdowns(now()) };
    const names = Object.keys(all);
    const [realtime, ...reports] = await Promise.all([
      run({ metrics: [{ name: 'activeUsers' }] }, 'runRealtimeReport').catch(() => ({ rows: [] })),
      ...names.map((n) => run(all[n]).catch((e) => {
        if (GEO_REPORTS.has(n)) return { geoError: e.message };
        if (OPTIONAL_REPORTS.has(n)) return { rows: [] };
        throw e;
      })),
    ]);
    const rows = Object.fromEntries(names.map((n, i) => [n, rowsOf(reports[i])]));
    return {
      ...shape({ ...rows, realtime: rowsOf(realtime)[0]?.activeUsers ?? 0 }),
      geoError: reports.some((r) => r.geoError) ? 'География временно недоступна' : null,
      geoThresholded: reports.some((r, i) => GEO_REPORTS.has(names[i]) && Boolean(r.metadata?.subjectToThresholding)),
    };
  }

  return {
    async breakdown(start, end) {
      const id = `${start}/${end}`;
      const hit = ranges.get(id);
      if (hit && now() - hit.at < FRESH_MS) return hit.data;

      let job = rangePending.get(id);
      if (!job) {
        job = (async () => {
          const reports = breakdownReports([{ startDate: start, endDate: end }]);
          const names = Object.keys(reports);
          const answers = await Promise.all(names.map((n) => run(reports[n]).catch((e) => {
            if (GEO_REPORTS.has(n)) return { geoError: e.message };
            if (OPTIONAL_REPORTS.has(n)) return { rows: [] };
            throw e;
          })));
          const data = Object.fromEntries(names.map((n, i) => [
            n,
            COHORT_REPORTS.has(n)
              ? cohortPerPeriod(rowsOf(answers[i]), ['span']).span
              : perPeriod(rowsOf(answers[i]), n, ['span']).span,
          ]));
          data.geoError = answers.some((r) => r.geoError) ? 'География временно недоступна' : null;
          data.geoThresholded = answers.some((r, i) => GEO_REPORTS.has(names[i]) && Boolean(r.metadata?.subjectToThresholding));
          ranges.delete(id);
          ranges.set(id, { at: now(), data });
          if (ranges.size > 100) ranges.delete(ranges.keys().next().value);
          return data;
        })().finally(() => { rangePending.delete(id); });
        rangePending.set(id, job);
      }
      return job;
    },

    async snapshot() {
      if (!cache || now() - cache.at >= FRESH_MS) {
        pending ??= load()
          .then((data) => { cache = { at: now(), data }; })
          .catch((e) => { cache = { at: now() - FRESH_MS + RETRY_ON_ERROR_MS, data: cache?.data ?? null, error: e.message }; })
          .finally(() => { pending = null; });
        await pending;
      }
      return {
        updated: cache.at,
        ...(cache.data ?? {}),
        ...(cache.error ? { error: cache.error } : {}),
      };
    },
  };
}
