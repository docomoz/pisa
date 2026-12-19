import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { runInNewContext } from 'node:vm';
import { measurementIdFromConfig } from '../scripts/analytics-config.mjs';

const source = await readFile(new URL('../dist/analytics.js', import.meta.url), 'utf8');

test('measurement ID persists in configuration and can be explicitly overridden', () => {
  const config = { gaMeasurementId: 'G-EXAMPLE123' };
  assert.equal(measurementIdFromConfig(config, {}), 'G-EXAMPLE123');
  assert.equal(measurementIdFromConfig(config, { PISA_GA_MEASUREMENT_ID: 'G-OTHER456' }), 'G-OTHER456');
  assert.equal(measurementIdFromConfig(config, { PISYA_GA_MEASUREMENT_ID: 'G-OLD123', PISA_GA_MEASUREMENT_ID: 'G-OTHER456' }), 'G-OTHER456');
  assert.equal(measurementIdFromConfig(config, { PISYA_GA_MEASUREMENT_ID: 'G-OLD123' }), 'G-OLD123');
  assert.equal(measurementIdFromConfig(config, { PISYA_GA_MEASUREMENT_ID: '' }), '');
  assert.equal(measurementIdFromConfig({ gaMeasurementId: '' }, {}), '');
  assert.throws(() => measurementIdFromConfig({ gaMeasurementId: 'invalid' }, {}), /GA4 measurement ID/);
  assert.throws(() => measurementIdFromConfig(config, { PISYA_GA_MEASUREMENT_ID: 'G-<BAD>' }), /GA4 measurement ID/);
});

function page(id, { pathname = '/', search = '?secret=private', title = 'Pisa — главная', lang = 'ru' } = {}) {
  const scripts = [];
  const listeners = {};
  const timers = [];
  const navigations = [];
  const document = {
    title,
    documentElement: { lang },
    querySelector: () => id ? { content: id } : null,
    createElement: () => ({}),
    head: { appendChild: script => scripts.push(script) },
    addEventListener: (event, callback) => { listeners[event] = callback; },
    referrer: 'https://search.example/search?q=private',
  };
  const window = {
    location: { origin: 'https://getpisa.app', pathname, search, assign: url => navigations.push(url) },
    setTimeout: callback => timers.push(callback),
  };
  runInNewContext(source, { document, window, URL, Date, encodeURIComponent });
  return { window, scripts, listeners, timers, navigations };
}

test('analytics is disabled without a valid measurement ID', () => {
  for (const id of ['', 'G-INVALID"']) {
    const state = page(id);
    assert.equal(state.scripts.length, 0);
    assert.equal(state.window.pisaTrack, undefined);
  }
});

test('analytics config requests one automatic page view with page title and UTM-only query', () => {
  const state = page('G-TEST123');
  assert.equal(state.scripts[0].src, 'https://www.googletagmanager.com/gtag/js?id=G-TEST123');
  const configs = state.window.dataLayer.filter(args => args[0] === 'config');
  assert.equal(configs.length, 1);
  assert.equal(configs[0][1], 'G-TEST123');
  assert.notEqual(configs[0][2].send_page_view, false);
  assert.equal(configs[0][2].page_title, 'Pisa — главная');
  assert.equal(configs[0][2].page_location, 'https://getpisa.app/');
  assert.equal(configs[0][2].page_referrer, 'https://search.example');
  const views = state.window.dataLayer.filter(args => args[0] === 'event' && args[1] === 'page_view');
  assert.equal(views.length, 0);

  const utmState = page('G-TEST123', {
    pathname: '/cases/zoom/',
    search: '?utm_source=telegram&utm_medium=post&utm_campaign=launch&secret=private&utm_content=btn&utm_term=mac',
    title: '   ',
  });
  const utmConfig = utmState.window.dataLayer.find(args => args[0] === 'config');
  assert.equal(
    utmConfig[2].page_location,
    'https://getpisa.app/cases/zoom/?utm_source=telegram&utm_medium=post&utm_campaign=launch&utm_content=btn&utm_term=mac',
  );
  assert.equal(utmConfig[2].page_title, 'Pisa');
  assert.equal(utmConfig[2].site_locale, 'ru');

  const enState = page('G-TEST123', { pathname: '/en/', search: '', title: 'Pisa EN', lang: 'en' });
  const enConfig = enState.window.dataLayer.find(args => args[0] === 'config');
  assert.equal(enConfig[2].site_locale, 'en');
});

test('analytics sends only allowed events and enumerated link values', () => {
  const state = page('G-TEST123');
  const click = (href, attrs = {}, extra = {}) => state.listeners.click({
    target: { closest: () => ({ getAttribute: name => name === 'href' ? href : attrs[name], hasAttribute: () => false }) },
    ...extra,
  });
  for (const location of ['header', 'hero', 'install']) click('#install-guide', { 'data-analytics-location': location });
  click('/#install-guide', { 'data-analytics-location': 'hero' });
  click('/#mcp', { 'data-analytics-location': 'hero' });
  click('/#mcp');
  click('/download', { 'data-analytics-location': 'header' }, { button: 0, metaKey: true });
  for (const destination of ['source', 'install_guide', 'privacy', 'issues']) click('https://github.com/docomoz/pisa', { 'data-analytics-destination': destination });
  click('https://t.me/docomoz');
  click('mailto:maxim@docomoz.com');
  state.window.pisaTrack('copy_install_command');
  state.window.pisaTrack('copy_mcp_command');
  state.window.pisaTrack('copy_prompt');
  state.window.pisaTrack('copy_site_link', 'hero');
  state.window.pisaTrack('copy_site_link', 'secret');
  for (const category of ['all', 'it', 'management', 'ai', 'business', 'calls']) {
    state.window.pisaTrack('cases_filter_select', category);
  }
  state.window.pisaTrack('cases_filter_select', 'secret');
  state.window.pisaTrack('tab_select', 'theme_dark');
  state.window.pisaTrack('tab_select', 'case_mcp_2');
  state.window.pisaTrack('tab_select', 'secret');
  state.window.pisaTrack('demo_video_interaction', 'pause');
  state.window.pisaTrack('demo_video_interaction', 'chapter_voices');
  state.window.pisaTrack('demo_video_interaction', 'secret');
  state.window.pisaTrack('homebrew_spoiler_open');
  state.window.pisaTrack('mcp_guide_click', 'secret');
  state.window.pisaTrack('private_event', { text: 'secret' });
  state.window.pisaTrack('github_click', 'secret');
  state.window.pisaTrack('install_guide_click', 'secret');
  state.window.pisaTrack('download_click', 'hero');
  state.window.pisaTrack('download_click', 'secret');
  state.window.pisaTrack('language_switch', 'en');
  state.window.pisaTrack('language_switch', 'ru');
  state.window.pisaTrack('language_switch', 'de');
  click('/en/#mcp', { 'data-analytics-location': 'header' });
  const events = state.window.dataLayer.filter(args => args[0] === 'event');
  assert.deepEqual(Array.from(events, args => args[1]), [
    'install_guide_click', 'install_guide_click', 'install_guide_click', 'install_guide_click',
    'mcp_guide_click',
    'download_click',
    'github_click', 'github_click', 'github_click', 'github_click',
    'contact_click', 'contact_click',
    'copy_install_command', 'copy_mcp_command', 'copy_prompt',
    'copy_site_link', 'copy_site_link',
    'cases_filter_select', 'cases_filter_select', 'cases_filter_select', 'cases_filter_select', 'cases_filter_select', 'cases_filter_select',
    'tab_select', 'tab_select',
    'demo_video_interaction', 'demo_video_interaction',
    'homebrew_spoiler_open',
    'download_click', 'download_click',
    'language_switch', 'language_switch',
    'mcp_guide_click',
  ]);
  assert.deepEqual(Array.from(events.slice(30, 32), args => args[2].target_language), ['en', 'ru']);
  assert.equal(events[32][2].cta_location, 'header');
  assert.deepEqual(Array.from(events.slice(0, 5), args => args[2].cta_location), ['header', 'hero', 'install', 'hero', 'hero']);
  assert.equal(events[5][2].cta_location, 'header');
  assert.deepEqual(Array.from(events.slice(6, 10), args => args[2].github_destination), ['source', 'install_guide', 'privacy', 'issues']);
  assert.equal(events[15][2].cta_location, 'hero');
  assert.equal(events[16][2], undefined);
  assert.deepEqual(Array.from(events.slice(17, 23), args => args[2].case_category), ['all', 'it', 'management', 'ai', 'business', 'calls']);
  assert.deepEqual(Array.from(events.slice(23, 25), args => args[2].tab_id), ['theme_dark', 'case_mcp_2']);
  assert.deepEqual(Array.from(events.slice(25, 27), args => args[2].video_action), ['pause', 'chapter_voices']);
  assert.equal(events[27][2], undefined);
  assert.equal(events[28][2].cta_location, 'hero');
  assert.equal(events[29][2], undefined);
});

test('all tracked page links and mobile copy CTAs have an allowed classification', async () => {
  const html = await readFile(new URL('../dist/ru/index.html', import.meta.url), 'utf8');
  const links = [...html.matchAll(/<a\b([^>]*)>/g)].map(match => match[1]);
  const downloads = links.filter(link => link.includes('href="/download"'));
  assert.equal(downloads.length, 3);
  const allowedLocations = new Set(['header', 'hero', 'install']);
  const foundLocations = new Set();
  for (const link of downloads) {
    const location = link.match(/data-analytics-location="([^"]+)"/)?.[1];
    assert.ok(allowedLocations.has(location), `Unexpected CTA location: ${location}`);
    foundLocations.add(location);
  }
  assert.deepEqual([...foundLocations].sort(), ['header', 'hero', 'install']);
  const allowedDestinations = new Set(['source', 'install_guide', 'privacy', 'issues']);
  const allowedTabs = new Set([
    'demo', 'theme_light', 'theme_dark',
    'mcp_day', 'mcp_promises', 'mcp_spec',
    'gallery_labeling', 'gallery_navigation', 'gallery_settings',
    'case_mcp_1', 'case_mcp_2',
  ]);
  const allowedChapters = new Set(['player', 'search', 'voices', 'terms']);
  const homeTabs = [...html.matchAll(/<button\b([^>]*role="tab"[^>]*)>/g)].map(match => match[1]);
  assert.equal(homeTabs.length, 9);
  for (const tab of homeTabs) {
    const tabId = tab.match(/data-analytics-tab="([^"]+)"/)?.[1];
    assert.ok(allowedTabs.has(tabId), `Unexpected homepage tab id: ${tabId}`);
  }
  const homeChapters = [...html.matchAll(/<button\b([^>]*class="video-chapter[^"]*"[^>]*)>/g)].map(match => match[1]);
  assert.equal(homeChapters.length, 4);
  for (const chapter of homeChapters) {
    const chapterKey = chapter.match(/data-analytics-chapter="([^"]+)"/)?.[1];
    assert.ok(allowedChapters.has(chapterKey), `Unexpected video chapter key: ${chapterKey}`);
  }

  const { CASES } = await import('../content/cases/index.mjs');
  const pageFiles = [
    '../dist/index.html',
    '../dist/privacy/index.html',
    '../dist/ru/index.html',
    '../dist/ru/privacy/index.html',
    '../dist/cases/index.html',
    ...CASES.map(item => `../dist/cases/${item.slug}/index.html`),
    '../dist/ru/cases/index.html',
    ...CASES.map(item => `../dist/ru/cases/${item.slug}/index.html`),
  ];
  for (const rel of pageFiles) {
    const pageHtml = await readFile(new URL(rel, import.meta.url), 'utf8');
    const pageLinks = [...pageHtml.matchAll(/<a\b([^>]*)>/g)].map(match => match[1]);
    const github = pageLinks.filter(link => link.includes('href="https://github.com/docomoz/pisa'));
    assert.ok(github.length >= 1, `Expected GitHub links in ${rel}`);
    for (const link of github) {
      const destination = link.match(/data-analytics-destination="([^"]+)"/)?.[1];
      assert.ok(allowedDestinations.has(destination), `Unexpected GitHub destination in ${rel}: ${destination}`);
    }
    const copyButtons = [...pageHtml.matchAll(/<button\b([^>]*data-copy-link=[^>]*)>/g)].map(match => match[1]);
    assert.ok(copyButtons.length >= 1, `Expected mobile copy-link CTA in ${rel}`);
    for (const button of copyButtons) {
      const location = button.match(/data-analytics-location="([^"]+)"/)?.[1];
      assert.ok(allowedLocations.has(location), `Unexpected mobile copy-link location in ${rel}: ${location}`);
    }
    if (rel.startsWith('../dist/cases/') && rel !== '../dist/cases/index.html') {
      assert.match(pageHtml, /<a\b[^>]*href="\/#mcp"[^>]*data-analytics-location="hero"[^>]*>Connect MCP<\/a>/, `Expected tracked EN MCP CTA in ${rel}`);
    }
    if (rel.startsWith('../dist/ru/cases/') && rel !== '../dist/ru/cases/index.html') {
      assert.match(pageHtml, /<a\b[^>]*href="\/ru\/#mcp"[^>]*data-analytics-location="hero"[^>]*>Подключить MCP<\/a>/, `Expected tracked RU MCP CTA in ${rel}`);
    }
  }
});

test('download proceeds with cta_location even when the analytics callback never arrives', () => {
  for (const location of ['header', 'hero', 'install']) {
    const state = page('G-TEST123');
    let prevented = false;
    const link = {
      getAttribute: name => name === 'href' ? '/download' : (name === 'data-analytics-location' ? location : null),
      hasAttribute: () => false,
      href: 'https://getpisa.app/download',
      target: '',
    };
    state.listeners.click({ target: { closest: () => link }, button: 0, preventDefault: () => { prevented = true; } });
    assert.equal(prevented, true);
    const event = state.window.dataLayer.find(args => args[1] === 'download_click');
    assert.ok(event);
    assert.equal(event[2].cta_location, location);
    state.timers[0]();
    event[2].event_callback();
    assert.deepEqual(state.navigations, ['https://getpisa.app/download']);
  }
});
