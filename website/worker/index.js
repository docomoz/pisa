const APPCAST_URL = 'https://github.com/docomoz/pisa/releases/latest/download/pisa-updates.xml';
const RELEASE_PAGE = 'https://github.com/docomoz/pisa/releases/latest';

function stableAppcastItem(xml) {
  // Skip Sparkle channel-tagged prereleases (e.g. <sparkle:channel>beta</sparkle:channel>)
  // so the website always serves the latest stable release.
  for (const match of xml.matchAll(/<item\b[^>]*>([\s\S]*?)<\/item\s*>/gi)) {
    const item = match[1];
    if (!/<sparkle:channel\b[^>]*>[\s\S]*?<\/sparkle:channel\s*>/i.test(item)) {
      return item;
    }
  }
  return null;
}

export function downloadFromAppcast(xml) {
  // The feed is created with each release. Use the first stable item only, and never
  // redirect to a different project, host, file type, or mismatched version.
  const firstItem = stableAppcastItem(xml);
  const url = firstItem?.match(/<enclosure\b[^>]*\burl\s*=\s*["']([^"']+)["']/i)?.[1];
  const pattern = /^https:\/\/github\.com\/docomoz\/pisa\/releases\/download\/v(\d+\.\d+\.\d+)\/Pisa-\1-arm64\.dmg$/;
  return url && pattern.test(url) ? url : null;
}

export function versionFromAppcast(xml) {
  return downloadFromAppcast(xml)?.match(/\/v(\d+\.\d+\.\d+)\//)?.[1] ?? null;
}

// Release dates are shown in Moscow time, where Pisa releases are published.
const RELEASE_TIME_ZONE = 'Europe/Moscow';

export function releaseDateFromAppcast(xml) {
  if (!versionFromAppcast(xml)) return null;
  const firstItem = stableAppcastItem(xml);
  const date = new Date(firstItem?.match(/<pubDate>([^<]{1,64})<\/pubDate>/i)?.[1] ?? NaN);
  return Number.isNaN(date.getTime()) ? null : date;
}

export function formatReleaseDate(date, now = new Date(), locale = 'ru') {
  const year = value => new Intl.DateTimeFormat('en', { year: 'numeric', timeZone: RELEASE_TIME_ZONE }).format(value);
  const sameYear = year(date) === year(now);
  const label = locale === 'en'
    ? new Intl.DateTimeFormat('en-US', {
        month: 'short', day: 'numeric', timeZone: RELEASE_TIME_ZONE,
        ...(sameYear ? {} : { year: 'numeric' }),
      }).format(date)
    : new Intl.DateTimeFormat('ru-RU', {
        day: 'numeric', month: 'long', timeZone: RELEASE_TIME_ZONE,
        ...(sameYear ? {} : { year: 'numeric' }),
      }).format(date).replace(/\s*г\.$/, '');
  const iso = new Intl.DateTimeFormat('en-CA', { year: 'numeric', month: '2-digit', day: '2-digit', timeZone: RELEASE_TIME_ZONE }).format(date);
  return { label, iso };
}

async function fetchAppcast(fetchFeed, timeout) {
  let upstream = await fetchFeed(APPCAST_URL, { redirect: 'follow', cache: 'no-store', signal: AbortSignal.timeout(timeout) });
  // Some GitHub edges briefly cache the old latest-release redirect after publishing.
  if (upstream.status === 404) {
    const retryUrl = new URL(APPCAST_URL);
    retryUrl.searchParams.set('site_retry', crypto.randomUUID());
    upstream = await fetchFeed(retryUrl.href, { redirect: 'follow', cache: 'no-store', signal: AbortSignal.timeout(timeout) });
  }
  if (!upstream.ok) throw new Error('Feed unavailable');
  const length = Number(upstream.headers.get('content-length') || 0);
  if (length > 262144) throw new Error('Feed too large');
  const xml = await upstream.text();
  if (xml.length > 262144) throw new Error('Feed too large');
  return xml;
}

// The page shows the latest released version. It is read from the same feed as
// /download, kept for a few minutes, and never delays the page for long: a cold
// cache waits briefly, a stale one is refreshed in the background, and without
// a version the badge keeps its static «Релиз» label.
const VERSION_TTL = 10 * 60 * 1000;
const release = { version: null, date: null, checkedAt: 0, pending: null };

export function resetReleaseCache() {
  release.version = null;
  release.date = null;
  release.checkedAt = 0;
  release.pending = null;
}

function refreshVersion(fetchFeed) {
  release.pending ??= fetchAppcast(fetchFeed, 5000)
    .then(xml => {
      const version = versionFromAppcast(xml);
      if (version) { release.version = version; release.date = releaseDateFromAppcast(xml); }
    })
    .catch(() => {})
    .finally(() => { release.checkedAt = Date.now(); release.pending = null; });
  return release.pending;
}

async function latestRelease(fetchFeed) {
  if (Date.now() - release.checkedAt < VERSION_TTL) return release;
  const refresh = refreshVersion(fetchFeed);
  if (release.checkedAt === 0) {
    let timer;
    await Promise.race([refresh, new Promise(resolve => { timer = setTimeout(resolve, 1500); })]);
    clearTimeout(timer);
  }
  return release;
}

const BADGE_RU = '<span class="pill-badge" data-release-version>Релиз</span>';
const BADGE_EN = '<span class="pill-badge" data-release-version>Release</span>';
const DATE_BADGE = '<span class="pill-date" data-release-date hidden></span>';
const pageTemplates = new Map();

async function renderPage(assetKey, asset, fetchFeed, locale = 'ru') {
  let template = pageTemplates.get(assetKey);
  if (!template) {
    template = new TextDecoder().decode(Uint8Array.from(atob(asset.data), character => character.charCodeAt(0)));
    pageTemplates.set(assetKey, template);
  }
  const { version, date } = await latestRelease(fetchFeed);
  let page = template;
  const badge = locale === 'en' ? BADGE_EN : BADGE_RU;
  if (version) page = page.replace(badge, `<span class="pill-badge" data-release-version>v${version}</span>`);
  if (version && date) {
    const { label, iso } = formatReleaseDate(date, new Date(), locale);
    page = page.replace(DATE_BADGE, `<span class="pill-date" data-release-date><time datetime="${iso}">${label}</time></span>`);
  }
  return new TextEncoder().encode(page);
}

const BOT_UA_PATTERN = /bot|crawl|spider|slurp|telegram|twitter|facebook|vkshare|whatsapp|curl|wget|lighthouse|headless|preview/i;

export function parseLangCookie(cookieHeader) {
  if (typeof cookieHeader !== 'string' || !cookieHeader) return null;
  const match = cookieHeader.match(/(?:^|;\s*)pisa_lang=(ru|en)(?:;|$)/i);
  return match ? match[1].toLowerCase() : null;
}

export function preferredLocaleFromAcceptLanguage(header) {
  if (typeof header !== 'string' || !header.trim()) return null;
  let ruQ = 0;
  let enQ = 0;
  let hasSpecificTag = false;
  for (const part of header.split(',')) {
    const [rawTag, ...params] = part.trim().split(';');
    const tag = rawTag.trim().toLowerCase();
    if (!tag || tag === '*') continue;
    let q = 1;
    for (const param of params) {
      const m = param.trim().match(/^q\s*=\s*([0-9.]+)$/i);
      if (m) {
        const parsed = Number(m[1]);
        if (Number.isFinite(parsed)) q = Math.max(0, Math.min(1, parsed));
      }
    }
    if (q <= 0) continue;
    hasSpecificTag = true;
    const primary = tag.split('-')[0];
    if (primary === 'ru') ruQ = Math.max(ruQ, q);
    else if (primary === 'en') enQ = Math.max(enQ, q);
  }
  if (!hasSpecificTag) return null;
  if (ruQ > 0 && ruQ >= enQ) return 'ru';
  return 'en';
}

export async function handleRequest(request, fetchFeed = fetch) {
  const urlObj = new URL(request.url);
  const { pathname } = urlObj;
  if (request.method !== 'GET' && request.method !== 'HEAD') {
    const body = new TextEncoder().encode('Method not allowed');
    return new Response(body, {
      status: 405,
      headers: { Allow: 'GET, HEAD', 'Content-Type': 'text/plain; charset=utf-8', 'Content-Length': String(body.byteLength) },
    });
  }
  if (pathname === '/migration' || pathname === '/migration.html') {
    return new Response(null, { status: 302, headers: { Location: 'https://github.com/docomoz/pisa/blob/main/docs/migration.md', 'Cache-Control': 'no-cache' } });
  }
  if (pathname === '/download') {
    try {
      const xml = await fetchAppcast(fetchFeed, 10000);
      const url = downloadFromAppcast(xml);
      if (!url) throw new Error('Feed does not contain a valid Pisa DMG');
      return new Response(null, { status: 302, headers: { Location: url, 'Cache-Control': 'no-store' } });
    } catch {
      const body = `<!doctype html><html lang="ru"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Не удалось получить установщик</title><body style="font:16px/1.5 -apple-system,sans-serif;padding:2rem;max-width:38rem"><h1>Не удалось получить установщик</h1><p>Попробуйте ещё раз или скачайте приложение на <a href="${RELEASE_PAGE}">странице последнего релиза</a>.</p></body></html>`;
      const bodyBytes = new TextEncoder().encode(body);
      return new Response(request.method === 'HEAD' ? null : bodyBytes, {
        status: 503,
        headers: {
          'Content-Type': 'text/html; charset=utf-8',
          'Content-Length': String(bodyBytes.byteLength),
          'Cache-Control': 'no-store',
          'Retry-After': '60',
        },
      });
    }
  }
  const assetMap = typeof ASSETS !== 'undefined' ? ASSETS : {};
  const resolveLocalizedPair = path => {
    if (path === '/' || path === '/index.html' || path === '/ru' || path === '/ru/' || path === '/ru/index.html' || path === '/en' || path === '/en/' || path === '/en/index.html') {
      return { enPath: '/', ruPath: '/ru/' };
    }
    if (path === '/privacy' || path === '/privacy/' || path === '/privacy/index.html' || path === '/ru/privacy' || path === '/ru/privacy/' || path === '/ru/privacy/index.html' || path === '/en/privacy' || path === '/en/privacy/' || path === '/en/privacy/index.html') {
      return { enPath: '/privacy/', ruPath: '/ru/privacy/' };
    }
    if (path === '/cases' || path === '/cases/' || path === '/cases/index.html' || path === '/ru/cases' || path === '/ru/cases/' || path === '/ru/cases/index.html' || path === '/en/cases' || path === '/en/cases/' || path === '/en/cases/index.html') {
      return { enPath: '/cases/', ruPath: '/ru/cases/' };
    }
    const slugMatch = path.match(/^\/(?:(?:ru|en)\/)?cases\/([^/]+?)(?:\/index\.html)?\/?$/);
    if (slugMatch) {
      const slug = slugMatch[1];
      if (Object.hasOwn(assetMap, `/cases/${slug}/index.html`) && Object.hasOwn(assetMap, `/ru/cases/${slug}/index.html`)) {
        return { enPath: `/cases/${slug}/`, ruPath: `/ru/cases/${slug}/` };
      }
    }
    return null;
  };
  const localizedPair = resolveLocalizedPair(pathname);
  const explicitLang = urlObj.searchParams.get('lang')?.toLowerCase();
  if ((explicitLang === 'ru' || explicitLang === 'en') && localizedPair) {
    const targetPath = explicitLang === 'ru' ? localizedPair.ruPath : localizedPair.enPath;
    urlObj.searchParams.delete('lang');
    const qs = urlObj.searchParams.toString();
    return new Response(null, {
      status: 302,
      headers: {
        Location: qs ? `${targetPath}?${qs}` : targetPath,
        'Set-Cookie': `pisa_lang=${explicitLang}; Path=/; Max-Age=31536000; SameSite=Lax`,
        'Cache-Control': 'no-cache',
        Vary: 'Accept-Language, Cookie',
      },
    });
  }
  // Legacy /en/... URLs redirect permanently to the English root paths.
  if ((pathname === '/en' || pathname === '/en/' || pathname.startsWith('/en/')) && localizedPair) {
    const qs = urlObj.searchParams.toString();
    return new Response(null, {
      status: 301,
      headers: { Location: qs ? `${localizedPair.enPath}?${qs}` : localizedPair.enPath, 'Cache-Control': 'no-cache' },
    });
  }
  if (pathname === '/privacy' || pathname === '/privacy/index.html') {
    return new Response(null, { status: 301, headers: { Location: '/privacy/', 'Cache-Control': 'no-cache' } });
  }
  if (pathname === '/ru' || pathname === '/ru/index.html') {
    return new Response(null, { status: 301, headers: { Location: '/ru/', 'Cache-Control': 'no-cache' } });
  }
  if (pathname === '/ru/privacy' || pathname === '/ru/privacy/index.html') {
    return new Response(null, { status: 301, headers: { Location: '/ru/privacy/', 'Cache-Control': 'no-cache' } });
  }
  if (pathname === '/cases' || pathname === '/cases/index.html') {
    return new Response(null, { status: 301, headers: { Location: '/cases/', 'Cache-Control': 'no-cache' } });
  }
  if (pathname === '/ru/cases' || pathname === '/ru/cases/index.html') {
    return new Response(null, { status: 301, headers: { Location: '/ru/cases/', 'Cache-Control': 'no-cache' } });
  }
  const caseRedirectMatch = pathname.match(/^\/cases\/([^/]+?)(?:\/index\.html)?$/);
  if (caseRedirectMatch) {
    const slug = caseRedirectMatch[1];
    const targetAssetKey = `/cases/${slug}/index.html`;
    if (Object.hasOwn(assetMap, targetAssetKey)) {
      return new Response(null, { status: 301, headers: { Location: `/cases/${slug}/`, 'Cache-Control': 'no-cache' } });
    }
  }
  const ruCaseRedirectMatch = pathname.match(/^\/ru\/cases\/([^/]+?)(?:\/index\.html)?$/);
  if (ruCaseRedirectMatch) {
    const slug = ruCaseRedirectMatch[1];
    const targetAssetKey = `/ru/cases/${slug}/index.html`;
    if (Object.hasOwn(assetMap, targetAssetKey)) {
      return new Response(null, { status: 301, headers: { Location: `/ru/cases/${slug}/`, 'Cache-Control': 'no-cache' } });
    }
  }
  if (localizedPair && pathname === localizedPair.enPath) {
    const cookieLang = parseLangCookie(request.headers.get('cookie'));
    const ua = request.headers.get('user-agent') || '';
    const isBot = BOT_UA_PATTERN.test(ua);
    const shouldRedirectToRu = !isBot && (
      cookieLang === 'ru' ||
      (!cookieLang && preferredLocaleFromAcceptLanguage(request.headers.get('accept-language')) === 'ru')
    );
    if (shouldRedirectToRu) {
      const qs = urlObj.searchParams.toString();
      return new Response(null, {
        status: 302,
        headers: {
          Location: qs ? `${localizedPair.ruPath}?${qs}` : localizedPair.ruPath,
          'Cache-Control': 'no-cache',
          Vary: 'Accept-Language, Cookie',
        },
      });
    }
  }
  const assetKey = pathname === '/'
    ? '/index.html'
    : pathname.endsWith('/')
      ? `${pathname}index.html`
      : pathname;
  const asset = Object.hasOwn(assetMap, assetKey) ? assetMap[assetKey] : null;
  if (!asset) {
    const body = new TextEncoder().encode('Not found');
    return new Response(request.method === 'HEAD' ? null : body, {
      status: 404,
      headers: { 'Content-Type': 'text/plain; charset=utf-8', 'Content-Length': String(body.byteLength) },
    });
  }
  const isEnHome = pathname === '/' || pathname === '/index.html';
  const isRuHome = pathname === '/ru/';
  const bytes = isEnHome
    ? await renderPage(assetKey, asset, fetchFeed, 'en')
    : isRuHome
      ? await renderPage(assetKey, asset, fetchFeed, 'ru')
      : Uint8Array.from(atob(asset.data), character => character.charCodeAt(0));
  const extraHeaders = (localizedPair && pathname === localizedPair.enPath) ? { Vary: 'Accept-Language, Cookie' } : {};
  return new Response(request.method === 'HEAD' ? null : bytes, {
    headers: {
      'Content-Type': asset.type,
      'Content-Length': String(bytes.byteLength),
      'Cache-Control': 'no-cache',
      'X-Content-Type-Options': 'nosniff',
      ...extraHeaders,
    },
  });
}

export default { fetch(request) { return handleRequest(request); } };
