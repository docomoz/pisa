// Password-protected stats routes (/stats, /stats/, /stats/ga.json, /stats/ga-breakdown.json)
// for getpisa.app. Auth uses HTTP Basic Auth with constant-time SHA-256 comparison and per-IP
// brute-force throttling. Never bundled into the public Worker.
import { createHash, timingSafeEqual } from 'node:crypto';
import { readFileSync } from 'node:fs';

const MAX_FAILS = 10;
const FAIL_WINDOW_MS = 15 * 60e3;
const MAX_TRACKED_IPS = 10000;
const REALM = 'Basic realm="Pisa stats", charset="UTF-8"';
const WORLD_PLACEHOLDER = '/*__WORLD_DATA__*/[]';

const SECURITY_HEADERS = {
  'cache-control': 'no-store',
  'x-robots-tag': 'noindex, nofollow',
  'x-frame-options': 'DENY',
  'referrer-policy': 'no-referrer',
  'x-content-type-options': 'nosniff',
};

const HTML_CSP = [
  "default-src 'none'",
  "style-src 'unsafe-inline'",
  "script-src 'unsafe-inline'",
  'img-src data:',
  "connect-src 'self'",
  "base-uri 'none'",
  "frame-ancestors 'none'",
].join('; ');

const digest = (value) => createHash('sha256').update(String(value)).digest();
const same = (a, b) => timingSafeEqual(digest(a), digest(b));

let cachedPage = null;
function loadDefaultPage() {
  if (!cachedPage) {
    const html = readFileSync(new URL('../stats/index.html', import.meta.url), 'utf8');
    const world = readFileSync(new URL('../stats/world-110m.json', import.meta.url), 'utf8').trim();
    cachedPage = Buffer.from(html.replace(WORLD_PLACEHOLDER, world), 'utf8');
  }
  return cachedPage;
}

export function resetStatsPageCache() {
  cachedPage = null;
}

function clientIp(req) {
  const direct = req.headers?.['x-pisa-client-ip'];
  if (typeof direct === 'string' && direct.trim()) return direct.trim();
  const forwarded = req.headers?.['x-forwarded-for'];
  const first = String(Array.isArray(forwarded) ? forwarded[0] : forwarded || '').split(',')[0].trim();
  return first || req.socket?.remoteAddress || 'unknown';
}

function isValidIsoDate(value) {
  if (!/^20\d\d-\d\d-\d\d$/.test(value ?? '')) return false;
  const parsed = new Date(`${value}T00:00:00Z`);
  return !Number.isNaN(parsed.getTime()) && parsed.toISOString().slice(0, 10) === value;
}

export function createStatsHandler({
  ga = null,
  user = 'pisa',
  password = '',
  pageBuffer = null,
  now = Date.now,
} = {}) {
  const fails = new Map();

  return async (req, res) => {
    const send = (status, body = '', extra = {}) => {
      const payload = Buffer.isBuffer(body) ? body : Buffer.from(String(body), 'utf8');
      const noBody = req.method === 'HEAD' || status === 204 || status === 304 || (status >= 300 && status < 400 && payload.byteLength === 0);
      res.writeHead(status, {
        ...SECURITY_HEADERS,
        'content-length': String(payload.byteLength),
        ...extra,
      });
      res.end(noBody ? undefined : payload);
    };

    if (!password) {
      return send(503, 'STATS_PASSWORD is not set', { 'content-type': 'text/plain; charset=utf-8' });
    }

    const ip = clientIp(req);
    const t = now();
    for (const [k, entry] of fails) {
      if (t - entry.start >= FAIL_WINDOW_MS) fails.delete(k);
    }
    if ((fails.get(ip)?.count ?? 0) >= MAX_FAILS) {
      return send(429, 'Too many wrong passwords, try later', {
        'content-type': 'text/plain; charset=utf-8',
        'retry-after': String(Math.ceil(FAIL_WINDOW_MS / 1000)),
      });
    }

    const auth = String(req.headers?.authorization || '');
    if (!auth.startsWith('Basic ')) {
      return send(401, '', { 'www-authenticate': REALM });
    }

    let plain = '';
    try {
      plain = Buffer.from(auth.slice(6).trim(), 'base64').toString('utf8');
    } catch {
      plain = '';
    }
    const colon = plain.indexOf(':');
    const candidateUser = colon >= 0 ? plain.slice(0, colon) : '';
    const candidatePass = colon >= 0 ? plain.slice(colon + 1) : '';
    // Evaluate both comparisons unconditionally to avoid timing side channels.
    const okUser = same(candidateUser, user);
    const okPass = same(candidatePass, password);
    if (colon < 0 || !okUser || !okPass) {
      if (!fails.has(ip) && fails.size >= MAX_TRACKED_IPS) {
        fails.delete(fails.keys().next().value);
      }
      const entry = fails.get(ip) ?? { start: t, count: 0 };
      entry.count += 1;
      fails.set(ip, entry);
      return send(401, '', { 'www-authenticate': REALM });
    }

    if (req.method !== 'GET' && req.method !== 'HEAD') {
      return send(405, 'Method not allowed', {
        allow: 'GET, HEAD',
        'content-type': 'text/plain; charset=utf-8',
      });
    }

    const url = new URL(req.url || '/', 'http://stats.local');
    const pathname = url.pathname;
    const jsonType = { 'content-type': 'application/json; charset=utf-8' };

    if (pathname === '/stats') {
      return send(301, '', { location: '/stats/' });
    }

    if (pathname === '/stats/') {
      const page = pageBuffer ?? loadDefaultPage();
      return send(200, page, {
        'content-type': 'text/html; charset=utf-8',
        'content-security-policy': HTML_CSP,
      });
    }

    if (pathname === '/stats/ga.json') {
      const payload = ga ? await ga.snapshot() : { off: true };
      return send(200, JSON.stringify(payload), jsonType);
    }

    if (pathname === '/stats/ga-breakdown.json') {
      if (!ga) return send(200, JSON.stringify({ off: true }), jsonType);
      const start = url.searchParams.get('start');
      const end = url.searchParams.get('end');
      if (!isValidIsoDate(start) || !isValidIsoDate(end) || start > end) {
        return send(400, JSON.stringify({ error: 'start and end must be valid YYYY-MM-DD dates with start <= end' }), jsonType);
      }
      try {
        return send(200, JSON.stringify(await ga.breakdown(start, end)), jsonType);
      } catch (error) {
        return send(502, JSON.stringify({ error: error.message }), jsonType);
      }
    }

    return send(404, 'Not found', { 'content-type': 'text/plain; charset=utf-8' });
  };
}
