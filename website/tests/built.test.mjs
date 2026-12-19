import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { runInNewContext } from 'node:vm';
import worker, { resetReleaseCache } from '../dist/server/index.js';
import { measurementIdFromConfig } from '../scripts/analytics-config.mjs';

const request = (path, method = 'GET') => new Request(`https://pisa.example${path}`, { method });
const badge = page => page.match(/<span class="pill-badge" data-release-version>([^<]*)<\/span>/)?.[1];
const releaseDate = page => page.match(/<span class="pill-date" data-release-date><time datetime="([^"]+)">([^<]+)<\/time><\/span>/)?.slice(1);

test('the release badge shows the latest version and keeps it between page loads', async () => {
  const original = globalThis.fetch;
  let calls = 0;
  globalThis.fetch = async () => {
    calls++;
    return new Response('<rss><item><pubDate>Tue, 03 Mar 2020 23:30:00 +0300</pubDate><enclosure url="https://github.com/docomoz/pisa/releases/download/v9.8.7/Pisa-9.8.7-arm64.dmg" /></item></rss>');
  };
  try {
    resetReleaseCache();
    const enPage = await (await worker.fetch(request('/'))).text();
    assert.equal(badge(enPage), 'v9.8.7');
    assert.deepEqual(releaseDate(enPage), ['2020-03-03', 'Mar 3, 2020']);
    const ruPage = await (await worker.fetch(request('/ru/'))).text();
    assert.equal(badge(ruPage), 'v9.8.7');
    assert.deepEqual(releaseDate(ruPage), ['2020-03-03', '3 марта 2020']);
    assert.equal(badge(await (await worker.fetch(request('/index.html'))).text()), 'v9.8.7');
    assert.equal(calls, 1);
  } finally { globalThis.fetch = original; }
});
test('the release badge falls back to a static label when the feed is unavailable', async () => {
  const original = globalThis.fetch;
  globalThis.fetch = async () => new Response('', { status: 503 });
  try {
    resetReleaseCache();
    const response = await worker.fetch(request('/'));
    assert.equal(response.status, 200);
    const page = await response.text();
    assert.equal(badge(page), 'Release');
    assert.match(page, /<span class="pill-date" data-release-date hidden><\/span>/);
    const ruPage = await (await worker.fetch(request('/ru/'))).text();
    assert.equal(badge(ruPage), 'Релиз');
  } finally { globalThis.fetch = original; }
});
test('the built Worker serves the page and its assets', async () => {
  const page = await worker.fetch(request('/'), {}, {});
  assert.equal(page.status, 200);
  const html = await page.text();
  const heroTitle = html.match(/<h1\b[^>]*id="hero-title"[^>]*>([\s\S]*?)<\/h1>/)?.[1]?.trim();
  assert.ok(heroTitle);
  const css = await worker.fetch(request('/style.css'), {}, {});
  assert.match(css.headers.get('content-type'), /text\/css/);
  assert.match(await css.text(), /\.hero-product/);
  for (const asset of ['/assets/meeting.png', '/assets/meeting-dark.png', '/assets/welcome.png', '/assets/en/meeting.png', '/assets/en/meeting-dark.png']) {
    const image = await worker.fetch(request(asset), {}, {});
    assert.equal(image.status, 200);
    assert.equal(image.headers.get('content-type'), 'image/png');
    assert.deepEqual([...new Uint8Array(await image.arrayBuffer()).slice(0, 8)], [137,80,78,71,13,10,26,10]);
  }
  assert.ok(html.includes('href="/assets/en/meeting-dark.png"'));
  assert.ok(html.includes('src="/assets/en/meeting-dark.png"'));
  const ruHtml = await (await worker.fetch(request('/ru/'), {}, {})).text();
  assert.ok(ruHtml.includes('href="/assets/meeting-dark.png"'));
  assert.ok(ruHtml.includes('src="/assets/meeting-dark.png"'));
  const favicon = await worker.fetch(request('/assets/favicon.svg'), {}, {});
  assert.equal(favicon.status, 200);
  assert.match(favicon.headers.get('content-type'), /image\/svg\+xml/);
  const headerMark = await worker.fetch(request('/assets/mark-header.svg'), {}, {});
  assert.equal(headerMark.status, 200);
  assert.match(headerMark.headers.get('content-type'), /image\/svg\+xml/);
  const head = await worker.fetch(request('/', 'HEAD'), {}, {});
  assert.equal(head.status, 200);
  assert.equal((await head.arrayBuffer()).byteLength, 0);
});

test('worker responses include exact Content-Length for GET and HEAD on / and /assets/og-image.png', async () => {
  for (const path of ['/', '/assets/og-image.png']) {
    const getRes = await worker.fetch(request(path, 'GET'), {}, {});
    assert.equal(getRes.status, 200);
    const body = new Uint8Array(await getRes.arrayBuffer());
    assert.equal(getRes.headers.get('content-length'), String(body.byteLength));

    const headRes = await worker.fetch(request(path, 'HEAD'), {}, {});
    assert.equal(headRes.status, 200);
    assert.equal(headRes.headers.get('content-length'), String(body.byteLength));
    assert.equal((await headRes.arrayBuffer()).byteLength, 0);
  }
});

test('feature and settings screenshots load from the same assets as their full-size links', async () => {
  const page = await (await worker.fetch(request('/ru/'))).text();
  for (const filename of ['speaker-labeling.png', 'term-labeling.png', 'settings-voices.png', 'settings-dictionary.png']) {
    const path = `/assets/${filename}`;
    assert.ok(page.includes(`href="${path}"`));
    assert.ok(page.includes(`src="${path}"`));

    const image = await worker.fetch(request(path));
    assert.equal(image.status, 200);
    assert.equal(image.headers.get('content-type'), 'image/png');
    assert.deepEqual([...new Uint8Array(await image.arrayBuffer()).slice(0, 8)], [137,80,78,71,13,10,26,10]);
  }
  assert.ok(page.includes('href="/assets/settings-mcp.png"'));
  const mcpImage = await worker.fetch(request('/assets/settings-mcp.png'));
  assert.equal(mcpImage.status, 200);
  assert.equal(mcpImage.headers.get('content-type'), 'image/png');
});

test('the built Worker redirects to the latest feed DMG', async () => {
  const original = globalThis.fetch;
  const url = 'https://github.com/docomoz/pisa/releases/download/v9.8.7/Pisa-9.8.7-arm64.dmg';
  globalThis.fetch = async () => new Response(`<rss><item><enclosure url="${url}" /></item></rss>`);
  try {
    const response = await worker.fetch(request('/download'), {}, {});
    assert.equal(response.status, 302);
    assert.equal(response.headers.get('location'), url);
  } finally { globalThis.fetch = original; }
});
test('header and hero download buttons lead directly to /download while #install-guide remains intact', async () => {
  const page = await (await worker.fetch(request('/ru/'), {}, {})).text();
  assert.match(page, /<a\b[^>]*href="\/download"[^>]*data-analytics-location="header"[^>]*>Скачать<\/a>/u);
  assert.match(page, /<a\b[^>]*href="\/download"[^>]*data-analytics-location="hero"[^>]*>[\s\S]*?Скачать для Mac<\/a>/u);
  assert.equal((page.match(/href="#install-guide"/g) || []).length, 0);
  assert.match(page, /id="install-guide"/);
  const installGuide = page.match(/<div class="install-guide" id="install-guide"[\s\S]*?<\/section>/)?.[0] ?? '';
  assert.match(installGuide, /href="\/download"[^>]*data-analytics-location="install"[^>]*>[\s\S]*?Скачать для Mac<\/a>/u);
  assert.match(installGuide, /Откройте скачанный дистрибутив и(?:\s|&nbsp;)перетащите Pisa в(?:\s|&nbsp;)«Программы»/u);
  const detailsMatch = installGuide.match(/<details\b([^>]*)>([\s\S]*?)<\/details>/u);
  assert.ok(detailsMatch, 'Expected <details> inside #install-guide');
  assert.doesNotMatch(detailsMatch[1], /\bopen\b/i, 'Alternative install <details> must be closed by default');
  assert.match(detailsMatch[2], /<code>brew install --cask docomoz\/tap\/pisa<\/code>/);
  assert.match(detailsMatch[2], /<button class="copy"[^>]*>Копировать<\/button>/u);
  assert.doesNotMatch(page, /xattr -dr com\.apple\.quarantine/);
});

test('the MCP showcase and gallery expose wired tablists and the CLI connection command', async () => {
  const page = await (await worker.fetch(request('/'), {}, {})).text();
  assert.ok((page.match(/role="tablist"/g) || []).length >= 3);
  const controls = [...page.matchAll(/role="tab"[^>]*aria-controls="([^"]*)"/g)].map(match => match[1]);
  assert.ok(controls.length >= 3);
  for (const id of controls) {
    assert.ok(id.length > 0);
    assert.ok(page.includes(`id="${id}"`), `Missing tabpanel id=${id}`);
  }
  const selectedCount = (page.match(/role="tab"[^>]*aria-selected="true"/g) || []).length;
  const hiddenPanelCount = (page.match(/role="tabpanel"[^>]*\bhidden\b/g) || []).length;
  const totalPanelCount = (page.match(/role="tabpanel"/g) || []).length;
  assert.ok(selectedCount >= 3);
  assert.equal(totalPanelCount, controls.length);
  assert.equal(selectedCount + hiddenPanelCount, controls.length);
  assert.match(page, /claude mcp add pisa -- \/Applications\/Pisa\.app\/Contents\/Helpers\/pisa-mcp/);
});

test('interactive script switches tablist panels on click and keyboard navigation', async () => {
  const script = await readFile(new URL('../dist/script.js', import.meta.url), 'utf8');
  const panels = new Map([
    ['panel-1', { id: 'panel-1', hidden: false }],
    ['panel-2', { id: 'panel-2', hidden: true }],
    ['panel-3', { id: 'panel-3', hidden: true }],
  ]);
  const makeTab = (id, controls, active, analyticsTab) => {
    const listeners = {};
    const attrs = { 'aria-controls': controls, 'aria-selected': String(active), 'data-analytics-tab': analyticsTab };
    return {
      id,
      tabIndex: active ? 0 : -1,
      focused: false,
      addEventListener: (type, fn) => { listeners[type] = fn; },
      setAttribute: (name, value) => { attrs[name] = value; },
      getAttribute: name => attrs[name],
      focus: function () { this.focused = true; },
      dispatch: (type, event = {}) => listeners[type]?.({ preventDefault() {}, ...event }),
    };
  };
  const tabs = [
    makeTab('tab-1', 'panel-1', true, 'mcp_day'),
    makeTab('tab-2', 'panel-2', false, 'mcp_promises'),
    makeTab('tab-3', 'panel-3', false, 'mcp_spec'),
  ];
  const tracked = [];
  const spoilerListeners = {};
  const homebrewSpoiler = {
    open: false,
    addEventListener: (type, fn) => { spoilerListeners[type] = fn; },
  };
  const tablist = { querySelectorAll: selector => selector === '[role="tab"]' ? tabs : [] };
  const document = {
    querySelectorAll: selector => selector === '[role="tablist"]' ? [tablist] : [],
    querySelector: selector => selector === 'details.install-alt' ? homebrewSpoiler : null,
    getElementById: id => panels.get(id) ?? null,
    documentElement: { classList: { add() {}, remove() {} } },
  };
  runInNewContext(script, {
    document,
    window: {
      setTimeout() {},
      location: { origin: 'https://pisa.example' },
      pisaTrack: (name, value) => tracked.push([name, value]),
    },
    navigator: {},
  });

  tabs[1].dispatch('click');
  tabs[1].dispatch('click');
  assert.deepEqual(tabs.map(t => [t.getAttribute('aria-selected'), t.tabIndex]), [
    ['false', -1], ['true', 0], ['false', -1],
  ]);
  assert.deepEqual([...panels.values()].map(p => p.hidden), [true, false, true]);
  homebrewSpoiler.open = true;
  spoilerListeners.toggle?.();
  homebrewSpoiler.open = false;
  spoilerListeners.toggle?.();
  assert.deepEqual(tracked, [
    ['tab_select', 'mcp_promises'],
    ['homebrew_spoiler_open', undefined],
  ]);

  tabs[1].dispatch('keydown', { key: 'ArrowRight' });
  assert.equal(tabs[2].getAttribute('aria-selected'), 'true');
  assert.equal(tabs[2].focused, true);
  assert.equal(panels.get('panel-3').hidden, false);

  tabs[2].dispatch('keydown', { key: 'Home' });
  assert.equal(tabs[0].getAttribute('aria-selected'), 'true');
  assert.equal(tabs[0].focused, true);

  tabs[0].dispatch('keydown', { key: 'ArrowLeft' });
  assert.equal(tabs[2].getAttribute('aria-selected'), 'true');
  assert.equal(panels.get('panel-1').hidden, true);
  assert.equal(panels.get('panel-3').hidden, false);

  tabs[2].dispatch('keydown', { key: 'ArrowLeft' });
  tabs[1].dispatch('keydown', { key: 'End' });
  assert.equal(tabs[2].getAttribute('aria-selected'), 'true');
});
test('the built page uses the configured measurement ID', async () => {
  const config = JSON.parse(await readFile(new URL('../analytics.json', import.meta.url), 'utf8'));
  const id = measurementIdFromConfig(config);
  const page = await (await worker.fetch(request('/'), {}, {})).text();
  const meta = page.match(/<meta name="pisa-ga-measurement-id" content="([^"]+)">/);
  assert.equal(meta?.[1] ?? '', id);
});

test('legacy migration links lead to the guide for both old app identifiers', async () => {
  for (const path of ['/migration', '/migration.html']) {
    for (const method of ['GET', 'HEAD']) {
      const response = await worker.fetch(request(path, method));
      assert.equal(response.status, 302);
      assert.equal(response.headers.get('location'), 'https://github.com/docomoz/pisa/blob/main/docs/migration.md');
    }
  }
  const guide = await readFile(new URL('../../docs/migration.md', import.meta.url), 'utf8');
  assert.match(guide, /com\.docomoz\.pisya/);
  assert.match(guide, /com\.domocoz\.pisa/);
  assert.match(guide, /com\.docomoz\.pisa/);
});

test('the built page includes Open Graph, Twitter, and canonical metadata and serves a 1200x630 PNG preview', async () => {
  const page = await (await worker.fetch(request('/'), {}, {})).text();
  assert.match(page, /<link rel="canonical" href="https:\/\/getpisa\.app\/">/);
  assert.match(page, /<meta property="og:title" content="[^"]+">/);
  assert.match(page, /<meta property="og:description" content="[^"]+">/);
  assert.match(page, /<meta property="og:url" content="https:\/\/getpisa\.app\/">/);
  assert.match(page, /<meta property="og:image" content="https:\/\/getpisa\.app\/assets\/en\/og-image\.png">/);
  assert.match(page, /<meta name="twitter:card" content="summary_large_image">/);

  for (const imgPath of ['/assets/en/og-image.png', '/assets/og-image.png']) {
    const image = await worker.fetch(request(imgPath), {}, {});
    assert.equal(image.status, 200);
    assert.equal(image.headers.get('content-type'), 'image/png');
    const bytes = new Uint8Array(await image.arrayBuffer());
    assert.deepEqual([...bytes.slice(0, 8)], [137, 80, 78, 71, 13, 10, 26, 10]);
    assert.equal(String.fromCharCode(...bytes.slice(12, 16)), 'IHDR');
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    assert.equal(view.getUint32(16), 1200);
    assert.equal(view.getUint32(20), 630);
  }
});

test('privacy and MCP sections explain local processing and read-only stdio MCP accurately', async () => {
  const page = await (await worker.fetch(request('/ru/'), {}, {})).text();
  assert.doesNotMatch(page, /интернет нужен только для загрузки моделей и(?:\s|&nbsp;)обновлений/);
  assert.doesNotMatch(page, /с(?:\s|&nbsp;)локальной или корпоративной моделью тексты не(?:\s|&nbsp;)выходят за(?:\s|&nbsp;)пределы вашего контура/);
  assert.doesNotMatch(page, /остаётся внутри рабочего периметра/);
  assert.doesNotMatch(page, /Конфиденциальность и(?:\s|&nbsp;)безопасность → Файлы и(?:\s|&nbsp;)папки/);
  assert.doesNotMatch(page, /Full(?:\s|&nbsp;)Disk(?:\s|&nbsp;)Access/);
  assert.doesNotMatch(page, /Объекты входа/);
  assert.match(page, /дальше приватность зависит от(?:\s|&nbsp;)выбранной в(?:\s|&nbsp;)нём модели/);
  assert.match(page, /Сервер запускается локально по(?:\s|&nbsp;)stdio только на(?:\s|&nbsp;)чтение, не(?:\s|&nbsp;)открывает портов и(?:\s|&nbsp;)не(?:\s|&nbsp;)передаёт аудио/);
  assert.match(page, /обезличенную статистику/);
  assert.match(page, /автоматически переподключается/);
  assert.match(page, /отмечает их прямо на(?:\s|&nbsp;)волне плеера/);
});

test('the built homepage describes PDF export and omits DMG, Gatekeeper, Developer ID, and notarization wording', async () => {
  const page = await (await worker.fetch(request('/ru/'), {}, {})).text();
  assert.match(page, /Markdown,\s*PDF\s+и(?:\s|&nbsp;)Obsidian/);
  assert.match(page, /оформленный PDF/);
  assert.doesNotMatch(page, /DMG|Gatekeeper|Developer(?:\s|&nbsp;)ID|нотаризац/iu);
});

test('style.css centers single-line .code-block copy button vertically', async () => {
  const css = await (await worker.fetch(request('/style.css'), {}, {})).text();
  const codeBlockRule = css.match(/\.code-block\s*\{([^}]*)\}/)?.[1] ?? '';
  assert.ok(codeBlockRule, 'Expected .code-block rule in style.css');
  assert.doesNotMatch(codeBlockRule, /align-items\s*:\s*flex-start/);
  assert.match(codeBlockRule, /align-items\s*:\s*center/);
  const copyRule = css.match(/\.copy\s*\{([^}]*)\}/)?.[1] ?? '';
  assert.match(copyRule, /display\s*:\s*inline-flex/);
  assert.match(copyRule, /align-items\s*:\s*center/);
  assert.match(css, /\.mobile-only,\s*\.button\.mobile-only\s*\{\s*display:\s*none;\s*\}/);
});

test('homepage separates desktop download CTAs from mobile copy-link CTAs and avoids U+2011 entities in body', async () => {
  const enPage = await (await worker.fetch(request('/'), {}, {})).text();
  assert.match(enPage, /documentElement\.classList\.add\('is-mobile'\)/);
  assert.doesNotMatch(enPage, /&#8209;/);
  assert.equal((enPage.match(/data-copy-link="https:\/\/getpisa\.app"/g) ?? []).length, 3);
  assert.match(enPage, /class="[^"]*\bmobile-only\b[^"]*"[^>]*data-copy-link="https:\/\/getpisa\.app"[^>]*data-copied-label="Copied"/);

  const ruPage = await (await worker.fetch(request('/ru/'), {}, {})).text();
  assert.match(ruPage, /documentElement\.classList\.add\('is-mobile'\)/);
  assert.doesNotMatch(ruPage, /class="mobile-handoff"/);
  assert.doesNotMatch(ruPage, /&#8209;/);
  assert.equal((ruPage.match(/data-copy-link="https:\/\/getpisa\.app\/ru\/"/g) ?? []).length, 3);
  assert.match(ruPage, /class="[^"]*\bmobile-only\b[^"]*"[^>]*data-copy-link="https:\/\/getpisa\.app\/ru\/"[^>]*data-copied-label="Скопировано"/);
  assert.match(ruPage, /Откройте ссылку на&nbsp;Mac, чтобы скачать приложение(?!\.)/);
});

test('script.js copies [data-copy-link] and .code blocks and tracks analytics events', async () => {
  const script = await readFile(new URL('../dist/script.js', import.meta.url), 'utf8');
  const timers = [];
  const copied = [];
  const tracked = [];
  const labelNode = { textContent: 'Скопировать ссылку для Mac' };
  const attrs = {
    'data-copy-link': 'https://getpisa.app',
    'data-default-label': 'Скопировать ссылку для Mac',
    'data-copied-label': 'Ссылка скопирована',
    'data-analytics-location': 'hero',
  };
  const listeners = {};
  const btn = {
    dataset: {
      copyLink: attrs['data-copy-link'],
      defaultLabel: attrs['data-default-label'],
      copiedLabel: attrs['data-copied-label'],
      analyticsLocation: attrs['data-analytics-location'],
    },
    getAttribute: name => attrs[name] ?? null,
    querySelector: sel => (sel === '[data-copy-label]' ? labelNode : null),
    addEventListener: (type, fn) => { listeners[type] = fn; },
  };
  const makeCodeBlock = (text, isPrompt = false) => {
    const blockListeners = {};
    const copyBtn = { textContent: 'Копировать', addEventListener: (type, fn) => { blockListeners[type] = fn; } };
    const statusNode = { textContent: '' };
    return {
      block: {
        classList: { contains: cls => cls === 'prompt-code' && isPrompt },
        querySelector: sel => (sel === '.copy' ? copyBtn : sel === 'code' ? { textContent: text } : sel === '.copy-status' ? statusNode : null),
      },
      click: () => blockListeners.click(),
    };
  };
  const brewBlock = makeCodeBlock('brew install --cask docomoz/tap/pisa');
  const mcpBlock = makeCodeBlock('claude mcp add pisa -- /Applications/Pisa.app/Contents/Helpers/pisa-mcp');
  const promptBlock = makeCodeBlock('Собери итоги сегодняшних встреч', true);
  const liveNode = { setAttribute() {}, className: '' };
  const document = {
    querySelectorAll: sel => (
      sel === '[data-copy-link]'
        ? [btn]
        : sel === '.code'
          ? [brewBlock.block, mcpBlock.block, promptBlock.block]
          : []
    ),
    querySelector: sel => (sel === '[data-copy-live]' ? liveNode : null),
    createElement: () => ({
      style: {},
      setAttribute() {},
      focus() {},
      select() {},
      setSelectionRange() {},
      remove() {},
    }),
    body: { appendChild() {} },
    execCommand: cmd => { copied.push(`exec:${cmd}`); return true; },
    documentElement: { classList: { add() {}, remove() {}, contains: () => false } },
  };
  runInNewContext(script, {
    document,
    window: {
      setTimeout: fn => { timers.push(fn); return timers.length; },
      clearTimeout() {},
      location: { origin: 'https://getpisa.app', href: 'https://getpisa.app/' },
      pisaTrack: (name, value) => { tracked.push([name, value]); },
    },
    navigator: {
      clipboard: { writeText: async text => { copied.push(text); } },
    },
  });

  await listeners.click();
  assert.deepEqual(copied, ['https://getpisa.app']);
  assert.equal(labelNode.textContent, 'Ссылка скопирована');
  timers.at(-1)();
  assert.equal(labelNode.textContent, 'Скопировать ссылку для Mac');

  await brewBlock.click();
  await mcpBlock.click();
  await promptBlock.click();
  assert.deepEqual(tracked, [
    ['copy_site_link', 'hero'],
    ['copy_install_command', undefined],
    ['copy_mcp_command', undefined],
    ['copy_prompt', undefined],
  ]);
});

test('#features renders 6 .feature-toggle accordion items (1st open) and #privacy renders 3 .fact items', async () => {
  const page = await (await worker.fetch(request('/'), {}, {})).text();
  const featuresSection = page.match(/<div class="feature-grid">([\s\S]*?)<\/div>\s*<div class="gallery-head">/)?.[1] ?? '';
  assert.ok(featuresSection, 'Expected .feature-grid in #features');
  const articles = [...featuresSection.matchAll(/<article\b([^>]*)>([\s\S]*?)<\/article>/g)];
  assert.equal(articles.length, 6);
  articles.forEach(([, attrs, body], index) => {
    const toggleMatch = body.match(/<button\b[^>]*class="feature-toggle"[^>]*aria-expanded="(true|false)"[^>]*>/);
    assert.ok(toggleMatch, `Missing .feature-toggle in feature #${index + 1}`);
    assert.match(body, /class="feature-chevron"/);
    if (index === 0) {
      assert.match(attrs, /\bis-open\b/);
      assert.equal(toggleMatch[1], 'true');
    } else {
      assert.doesNotMatch(attrs, /\bis-open\b/);
      assert.equal(toggleMatch[1], 'false');
    }
  });
  const factsSection = page.match(/<div class="facts">([\s\S]*?)<\/div>\s*<p class="fine">/)?.[1] ?? '';
  const facts = factsSection.match(/<div class="fact">/g) ?? [];
  assert.equal(facts.length, 3);
});

test('script.js toggles .feature-toggle and .faq-toggle accordion items only on mobile (<= 640px)', async () => {
  const script = await readFile(new URL('../dist/script.js', import.meta.url), 'utf8');
  const makeAccordionItem = (itemClass, open) => {
    const classes = new Set(open ? ['is-open'] : []);
    const item = {
      classList: {
        toggle: (name, force) => {
          const next = force === undefined ? !classes.has(name) : Boolean(force);
          if (next) classes.add(name);
          else classes.delete(name);
          return next;
        },
        contains: name => classes.has(name),
      },
    };
    const attrs = { 'aria-expanded': String(open) };
    const listeners = {};
    const toggle = {
      getAttribute: name => attrs[name] ?? null,
      setAttribute: (name, value) => { attrs[name] = String(value); },
      closest: sel => (sel === itemClass ? item : null),
      addEventListener: (type, fn) => { listeners[type] = fn; },
      click: () => listeners.click?.(),
    };
    return { item, toggle };
  };

  for (const [selector, itemSelector] of [['.feature-toggle', 'article'], ['.faq-grid .faq-toggle', '.faq-item']]) {
    const items = [makeAccordionItem(itemSelector, true), makeAccordionItem(itemSelector, false), makeAccordionItem(itemSelector, false)];
    let mobile = false;
    const document = {
      querySelectorAll: sel => (sel === selector ? items.map(entry => entry.toggle) : []),
      querySelector: () => null,
      getElementById: () => null,
      documentElement: { classList: { add() {}, remove() {}, contains: () => false } },
    };
    runInNewContext(script, {
      document,
      window: {
        matchMedia: query => ({ matches: query === '(max-width: 640px)' ? mobile : false }),
        setTimeout() {},
        clearTimeout() {},
        location: { origin: 'https://getpisa.app' },
      },
      navigator: {},
    });

    items[1].toggle.click();
    assert.equal(items[0].toggle.getAttribute('aria-expanded'), 'true');
    assert.equal(items[0].item.classList.contains('is-open'), true);
    assert.equal(items[1].toggle.getAttribute('aria-expanded'), 'false');
    assert.equal(items[1].item.classList.contains('is-open'), false);

    mobile = true;
    items[1].toggle.click();
    assert.equal(items[0].toggle.getAttribute('aria-expanded'), 'false');
    assert.equal(items[0].item.classList.contains('is-open'), false);
    assert.equal(items[1].toggle.getAttribute('aria-expanded'), 'true');
    assert.equal(items[1].item.classList.contains('is-open'), true);

    items[1].toggle.click();
    assert.equal(items[1].toggle.getAttribute('aria-expanded'), 'false');
    assert.equal(items[1].item.classList.contains('is-open'), false);
  }
});

test('serves /privacy/ (EN) and /ru/privacy/ (RU) pages with 301 redirects and Mac App Store privacy details', async () => {
  const redirect = await worker.fetch(request('/privacy'), {}, {});
  assert.equal(redirect.status, 301);
  assert.equal(redirect.headers.get('location'), '/privacy/');

  const getRes = await worker.fetch(request('/privacy/'), {}, {});
  assert.equal(getRes.status, 200);
  assert.match(getRes.headers.get('content-type'), /text\/html/);
  const bodyBytes = new Uint8Array(await getRes.arrayBuffer());
  assert.equal(getRes.headers.get('content-length'), String(bodyBytes.byteLength));
  const html = new TextDecoder().decode(bodyBytes);
  assert.match(html, /<html lang="en">/);
  assert.match(html, /Pisa Privacy Policy/);
  assert.match(html, /Data Not Collected/);
  assert.match(html, /127\.0\.0\.1/);
  assert.match(html, /maxim@docomoz\.com/);
  assert.match(html, /hreflang="ru" href="https:\/\/getpisa\.app\/ru\/privacy\/"/);

  const headRes = await worker.fetch(request('/privacy/', 'HEAD'), {}, {});
  assert.equal(headRes.status, 200);
  assert.equal(headRes.headers.get('content-length'), String(bodyBytes.byteLength));
  assert.equal((await headRes.arrayBuffer()).byteLength, 0);

  const ruRedirect = await worker.fetch(request('/ru/privacy'), {}, {});
  assert.equal(ruRedirect.status, 301);
  assert.equal(ruRedirect.headers.get('location'), '/ru/privacy/');

  const ruRes = await worker.fetch(request('/ru/privacy/'), {}, {});
  assert.equal(ruRes.status, 200);
  const ruHtml = await ruRes.text();
  assert.match(ruHtml, /<html lang="ru">/);
  assert.match(ruHtml, /Политика конфиденциальности Pisa/);
  assert.match(ruHtml, /Mac App Store/);
  assert.match(ruHtml, /hreflang="en" href="https:\/\/getpisa\.app\/privacy\/"/);
});

test('serves English root /, Russian /ru/, legacy /en/* 301 redirects, localized release badge, and EN assets', async () => {
  for (const [from, to] of [
    ['/ru', '/ru/'],
    ['/ru/index.html', '/ru/'],
    ['/ru/privacy', '/ru/privacy/'],
    ['/ru/privacy/index.html', '/ru/privacy/'],
    ['/en', '/'],
    ['/en/', '/'],
    ['/en/index.html', '/'],
    ['/en/privacy', '/privacy/'],
    ['/en/privacy/', '/privacy/'],
    ['/en/cases', '/cases/'],
    ['/en/cases/', '/cases/'],
    ['/en/cases/zoom', '/cases/zoom/'],
    ['/en/cases/zoom/', '/cases/zoom/'],
  ]) {
    const redir = await worker.fetch(request(from), {}, {});
    assert.equal(redir.status, 301, `${from} should redirect 301 -> ${to}`);
    assert.equal(redir.headers.get('location'), to);
  }

  const original = globalThis.fetch;
  globalThis.fetch = async () => new Response('<rss><item><pubDate>Tue, 03 Mar 2020 23:30:00 +0300</pubDate><enclosure url="https://github.com/docomoz/pisa/releases/download/v9.8.7/Pisa-9.8.7-arm64.dmg" /></item></rss>');
  try {
    resetReleaseCache();
    const enRes = await worker.fetch(request('/'), {}, {});
    assert.equal(enRes.status, 200);
    const enBytes = new Uint8Array(await enRes.arrayBuffer());
    assert.equal(enRes.headers.get('content-length'), String(enBytes.byteLength));
    const enHtml = new TextDecoder().decode(enBytes);
    assert.match(enHtml, /<html lang="en">/);
    assert.equal(badge(enHtml), 'v9.8.7');
    assert.deepEqual(releaseDate(enHtml), ['2020-03-03', 'Mar 3, 2020']);
    assert.match(enHtml, /hreflang="ru" href="https:\/\/getpisa\.app\/ru\/"/);
    assert.match(enHtml, /hreflang="en" href="https:\/\/getpisa\.app\/"/);
    assert.match(enHtml, /href="\/privacy\/"/);

    const enHead = await worker.fetch(request('/', 'HEAD'), {}, {});
    assert.equal(enHead.status, 200);
    assert.equal(enHead.headers.get('content-length'), String(enBytes.byteLength));
    assert.equal((await enHead.arrayBuffer()).byteLength, 0);

    const ruRes = await worker.fetch(request('/ru/'), {}, {});
    assert.equal(ruRes.status, 200);
    const ruHtml = await ruRes.text();
    assert.match(ruHtml, /<html lang="ru">/);
    assert.equal(badge(ruHtml), 'v9.8.7');
    assert.deepEqual(releaseDate(ruHtml), ['2020-03-03', '3 марта 2020']);
    assert.match(ruHtml, /hreflang="en" href="https:\/\/getpisa\.app\/"/);
    assert.match(ruHtml, /hreflang="ru" href="https:\/\/getpisa\.app\/ru\/"/);
  } finally { globalThis.fetch = original; }

  // All 7 EN PNG assets + EN 1200x630 OG card are valid PNGs
  for (const name of ['meeting.png', 'meeting-dark.png', 'search.png', 'speaker-labeling.png', 'term-labeling.png', 'settings-mcp.png', 'settings-recording.png', 'og-image.png']) {
    const imgRes = await worker.fetch(request(`/assets/en/${name}`), {}, {});
    assert.equal(imgRes.status, 200, `Missing /assets/en/${name}`);
    assert.equal(imgRes.headers.get('content-type'), 'image/png');
    const bytes = new Uint8Array(await imgRes.arrayBuffer());
    assert.deepEqual([...bytes.slice(0, 8)], [137, 80, 78, 71, 13, 10, 26, 10]);
    if (name === 'og-image.png') {
      const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
      assert.equal(view.getUint32(16), 1200);
      assert.equal(view.getUint32(20), 630);
    }
  }
});

test('auto-redirects Russian browsers from English root to /ru/ with Cookie override and bot guard', async () => {
  const reqWith = (path, headers) => new Request(`https://pisa.example${path}`, { headers });

  // Russian browser -> 302 to /ru/ (preserving UTM) and /ru/privacy/
  const ruHome = await worker.fetch(reqWith('/?utm_source=tg', {
    'accept-language': 'ru-RU,ru;q=0.9,en-US;q=0.8',
    'user-agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
  }), {}, {});
  assert.equal(ruHome.status, 302);
  assert.equal(ruHome.headers.get('location'), '/ru/?utm_source=tg');
  assert.match(ruHome.headers.get('vary') || '', /Accept-Language/);

  const ruPrivacy = await worker.fetch(reqWith('/privacy/', {
    'accept-language': 'ru,en;q=0.8',
    'user-agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
  }), {}, {});
  assert.equal(ruPrivacy.status, 302);
  assert.equal(ruPrivacy.headers.get('location'), '/ru/privacy/');

  // English, non-Russian, and empty Accept-Language stay on English root /
  for (const acceptLanguage of ['en-US,en;q=0.9', 'de-DE,de;q=0.9', '']) {
    const enHome = await worker.fetch(reqWith('/', {
      ...(acceptLanguage ? { 'accept-language': acceptLanguage } : {}),
      'user-agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
    }), {}, {});
    assert.equal(enHome.status, 200);
    assert.match(enHome.headers.get('vary') || '', /Accept-Language/);
  }

  // Manual EN cookie overrides Russian Accept-Language
  const manualEn = await worker.fetch(reqWith('/', {
    'accept-language': 'ru-RU,ru;q=0.9',
    cookie: 'pisa_lang=en',
    'user-agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
  }), {}, {});
  assert.equal(manualEn.status, 200);

  // Manual RU cookie overrides English Accept-Language
  const manualRu = await worker.fetch(reqWith('/', {
    'accept-language': 'en-US,en;q=0.9',
    cookie: 'pisa_lang=ru',
    'user-agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
  }), {}, {});
  assert.equal(manualRu.status, 302);
  assert.equal(manualRu.headers.get('location'), '/ru/');

  // Explicit ?lang=en sets pisa_lang=en cookie and redirects cleanly
  const switchEn = await worker.fetch(reqWith('/?lang=en&utm_medium=nav', {}), {}, {});
  assert.equal(switchEn.status, 302);
  assert.equal(switchEn.headers.get('location'), '/?utm_medium=nav');
  assert.match(switchEn.headers.get('set-cookie') || '', /pisa_lang=en;/);

  // Explicit ?lang=ru on privacy sets pisa_lang=ru cookie
  const switchRuPriv = await worker.fetch(reqWith('/ru/privacy/?lang=ru', {}), {}, {});
  assert.equal(switchRuPriv.status, 302);
  assert.equal(switchRuPriv.headers.get('location'), '/ru/privacy/');
  assert.match(switchRuPriv.headers.get('set-cookie') || '', /pisa_lang=ru;/);

  // Bots never get redirected (always see English default root)
  const botRes = await worker.fetch(reqWith('/', {
    'accept-language': 'ru-RU,ru;q=0.9',
    'user-agent': 'Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)',
  }), {}, {});
  assert.equal(botRes.status, 200);

  // Direct visit to /ru/ by English browser never redirects back to /
  const enVisitsRu = await worker.fetch(reqWith('/ru/', {
    'accept-language': 'en-US,en;q=0.9',
    'user-agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
  }), {}, {});
  assert.equal(enVisitsRu.status, 200);

  // Russian browser auto-redirects /cases/ -> /ru/cases/ and /cases/zoom/ -> /ru/cases/zoom/
  const ruCasesHub = await worker.fetch(reqWith('/cases/', {
    'accept-language': 'ru-RU,ru;q=0.9',
    'user-agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
  }), {}, {});
  assert.equal(ruCasesHub.status, 302);
  assert.equal(ruCasesHub.headers.get('location'), '/ru/cases/');
  assert.match(ruCasesHub.headers.get('vary') || '', /Accept-Language/);

  const ruCasesZoom = await worker.fetch(reqWith('/cases/zoom/?utm_source=tg', {
    'accept-language': 'ru-RU,ru;q=0.9',
    'user-agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)',
  }), {}, {});
  assert.equal(ruCasesZoom.status, 302);
  assert.equal(ruCasesZoom.headers.get('location'), '/ru/cases/zoom/?utm_source=tg');

  // Explicit ?lang=ru on /ru/cases/zoom/ sets cookie and keeps RU case
  const switchCaseRu = await worker.fetch(reqWith('/ru/cases/zoom/?lang=ru', {}), {}, {});
  assert.equal(switchCaseRu.status, 302);
  assert.equal(switchCaseRu.headers.get('location'), '/ru/cases/zoom/');
  assert.match(switchCaseRu.headers.get('set-cookie') || '', /pisa_lang=ru;/);

  // Explicit ?lang=en on /cases/zoom/ sets cookie and redirects cleanly
  const switchCaseEn = await worker.fetch(reqWith('/cases/zoom/?lang=en', {}), {}, {});
  assert.equal(switchCaseEn.status, 302);
  assert.equal(switchCaseEn.headers.get('location'), '/cases/zoom/');
  assert.match(switchCaseEn.headers.get('set-cookie') || '', /pisa_lang=en;/);
});
