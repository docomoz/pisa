import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createServer, request as httpRequest } from 'node:http';
import { mkdtemp, readFile, rm, stat, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { runInNewContext } from 'node:vm';
import worker from '../dist/server/index.js';
import { createRequestHandler, parseByteRange } from '../scripts/serve.mjs';

const ORIGIN = 'https://getpisa.app';

test('homepage embeds hero demo video with 3 switcher tabs and 4 chapter controls', async () => {
  const res = await worker.fetch(new Request(`${ORIGIN}/ru/`), {}, {});
  assert.equal(res.status, 200);
  const html = await res.text();

  assert.match(html, /id="tab-demo"[^>]*aria-selected="true"/);
  assert.match(html, /id="tab-theme-light"[^>]*aria-selected="false"/);
  assert.match(html, /id="tab-theme-dark"[^>]*aria-selected="false"/);
  assert.match(html, /<video\b[^>]*id="hero-demo-video"[^>]*poster="\/assets\/meeting\.png"/);
  assert.match(html, /<source\b[^>]*src="\/assets\/demo\.mp4"[^>]*type="video\/mp4"/);
  assert.doesNotMatch(html, /Новая стратегия на старых слайдах/);
  assert.match(html, /Итоги квартала: позитивная упаковка/);

  const chapters = [...html.matchAll(/class="video-chapter[^"]*"[^>]*data-start="([^"]+)"[^>]*data-end="([^"]+)"[\s\S]*?<span class="video-chapter-label">([^<]+)<\/span>/g)];
  assert.deepEqual(
    chapters.map(([, start, end, label]) => ({ start, end, label })),
    [
      { start: '0', end: '6.5', label: 'Плеер' },
      { start: '6.5', end: '14.0', label: 'Поиск' },
      { start: '14.0', end: '20.8', label: 'Голоса' },
      { start: '20.8', end: '28.0', label: 'Термины' },
    ],
  );

  // Worker bundle must not inline demo.mp4 as base64.
  const workerResponse = await worker.fetch(new Request(`${ORIGIN}/assets/demo.mp4`), {}, {});
  assert.equal(workerResponse.status, 404);
});

test('parseByteRange handles valid, open, suffix, and invalid ranges', () => {
  assert.deepEqual(parseByteRange('bytes=0-1023', 4096), { start: 0, end: 1023 });
  assert.deepEqual(parseByteRange('bytes=1024-', 4096), { start: 1024, end: 4095 });
  assert.deepEqual(parseByteRange('bytes=3000-99999', 4096), { start: 3000, end: 4095 });
  assert.deepEqual(parseByteRange('bytes=-512', 4096), { start: 3584, end: 4095 });
  assert.equal(parseByteRange('bytes=500-100', 4096), null);
  assert.equal(parseByteRange('bytes=4096-', 4096), null);
  assert.equal(parseByteRange('bytes=0-1,2-3', 4096), null);
  assert.equal(parseByteRange('items=0-10', 4096), null);
  assert.equal(parseByteRange('bytes=-', 4096), null);
});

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

test('serve.mjs streams /assets/demo.mp4 with 200, HEAD, 206 Partial Content, and 416', async () => {
  const dir = await mkdtemp(path.join(tmpdir(), 'pisa-video-test-'));
  const fixturePath = path.join(dir, 'demo.mp4');
  const payload = Buffer.alloc(4096);
  for (let i = 0; i < payload.length; i++) payload[i] = (i * 31) & 0xff;
  await writeFile(fixturePath, payload);

  try {
    await withServer(createRequestHandler({ demoPath: fixturePath }), async baseUrl => {
      const fullRes = await fetch(`${baseUrl}/assets/demo.mp4`);
      assert.equal(fullRes.status, 200);
      assert.equal(fullRes.headers.get('accept-ranges'), 'bytes');
      assert.equal(fullRes.headers.get('content-type'), 'video/mp4');
      assert.equal(fullRes.headers.get('cache-control'), 'public, max-age=31536000, immutable');
      assert.equal(fullRes.headers.get('content-length'), String(payload.length));
      assert.deepEqual(Buffer.from(await fullRes.arrayBuffer()), payload);

      const headRes = await fetch(`${baseUrl}/assets/demo.mp4`, { method: 'HEAD' });
      assert.equal(headRes.status, 200);
      assert.equal(headRes.headers.get('accept-ranges'), 'bytes');
      assert.equal(headRes.headers.get('content-type'), 'video/mp4');
      assert.equal(headRes.headers.get('content-length'), String(payload.length));
      assert.equal((await headRes.arrayBuffer()).byteLength, 0);

      const rangeRes = await fetch(`${baseUrl}/assets/demo.mp4`, { headers: { Range: 'bytes=0-1023' } });
      assert.equal(rangeRes.status, 206);
      assert.equal(rangeRes.headers.get('accept-ranges'), 'bytes');
      assert.equal(rangeRes.headers.get('content-type'), 'video/mp4');
      assert.equal(rangeRes.headers.get('content-range'), `bytes 0-1023/${payload.length}`);
      assert.equal(rangeRes.headers.get('content-length'), '1024');
      assert.deepEqual(Buffer.from(await rangeRes.arrayBuffer()), payload.subarray(0, 1024));

      const midRes = await fetch(`${baseUrl}/assets/demo.mp4`, { headers: { Range: 'bytes=1024-2047' } });
      assert.equal(midRes.status, 206);
      assert.equal(midRes.headers.get('content-range'), `bytes 1024-2047/${payload.length}`);
      assert.deepEqual(Buffer.from(await midRes.arrayBuffer()), payload.subarray(1024, 2048));

      const invalidRes = await fetch(`${baseUrl}/assets/demo.mp4`, { headers: { Range: 'bytes=999999-' } });
      assert.equal(invalidRes.status, 416);
      assert.equal(invalidRes.headers.get('content-range'), `bytes */${payload.length}`);

      const pageRes = await fetch(`${baseUrl}/`);
      assert.equal(pageRes.status, 200);
    });
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});

test('serve.mjs default handler serves dist/assets/demo.mp4 when present on disk', async t => {
  const defaultDemo = path.resolve(new URL('../dist/assets/demo.mp4', import.meta.url).pathname);
  let info;
  try {
    info = await stat(defaultDemo);
  } catch (error) {
    if (error?.code === 'ENOENT') {
      t.skip('dist/assets/demo.mp4 not yet copied');
      return;
    }
    throw error;
  }

  await withServer(createRequestHandler(), async baseUrl => {
    const headRes = await fetch(`${baseUrl}/assets/demo.mp4`, { method: 'HEAD' });
    assert.equal(headRes.status, 200);
    assert.equal(headRes.headers.get('content-length'), String(info.size));
    assert.equal(headRes.headers.get('accept-ranges'), 'bytes');

    const chunkSize = Math.min(1024, info.size);
    const rangeRes = await fetch(`${baseUrl}/assets/demo.mp4`, { headers: { Range: `bytes=0-${chunkSize - 1}` } });
    assert.equal(rangeRes.status, 206);
    assert.equal(rangeRes.headers.get('content-range'), `bytes 0-${chunkSize - 1}/${info.size}`);
    assert.equal(rangeRes.headers.get('content-length'), String(chunkSize));
    assert.equal((await rangeRes.arrayBuffer()).byteLength, chunkSize);
  });
});

test('serve.mjs starts and serves requests when invoked through a release symlink', async () => {
  const dir = await mkdtemp(path.join(tmpdir(), 'pisa-symlink-test-'));
  const websiteRoot = path.resolve(new URL('../', import.meta.url).pathname);
  const currentLink = path.join(dir, 'current');
  await symlink(websiteRoot, currentLink);
  const entry = path.join(currentLink, 'scripts/serve.mjs');

  const child = spawn(process.execPath, [entry], {
    cwd: currentLink,
    env: { ...process.env, PORT: '0' },
    stdio: ['ignore', 'pipe', 'pipe'],
  });

  try {
    const listeningUrl = await new Promise((resolvePromise, rejectPromise) => {
      let stdout = '';
      let stderr = '';
      const timer = setTimeout(() => rejectPromise(new Error(`Timed out waiting for serve.mjs. stdout=${stdout} stderr=${stderr}`)), 5000);
      child.stdout.on('data', chunk => {
        stdout += chunk.toString();
        const match = stdout.match(/Pisa site listening on (127\.0\.0\.1:\d+)/);
        if (match) {
          clearTimeout(timer);
          resolvePromise(`http://${match[1]}`);
        }
      });
      child.stderr.on('data', chunk => {
        stderr += chunk.toString();
      });
      child.on('exit', code => {
        clearTimeout(timer);
        rejectPromise(new Error(`serve.mjs exited prematurely with code ${code}. stdout=${stdout} stderr=${stderr}`));
      });
    });

    const pageRes = await fetch(`${listeningUrl}/`);
    assert.equal(pageRes.status, 200);
  } finally {
    child.kill('SIGTERM');
    await new Promise(resolvePromise => child.once('exit', resolvePromise));
    await rm(dir, { recursive: true, force: true });
  }
});

function sendHttp11Request(baseUrl, pathName, method = 'GET') {
  const url = new URL(pathName, baseUrl);
  return new Promise((resolve, reject) => {
    const req = httpRequest(
      {
        hostname: url.hostname,
        port: url.port,
        path: `${url.pathname}${url.search}`,
        method,
        headers: { Connection: 'close' },
      },
      res => {
        const chunks = [];
        res.on('data', chunk => chunks.push(chunk));
        res.on('end', () => resolve({
          status: res.statusCode,
          headers: res.headers,
          body: Buffer.concat(chunks),
        }));
      },
    );
    req.on('error', reject);
    req.end();
  });
}

test('serve.mjs serves HTTP/1.1 GET and HEAD on / and /assets/og-image.png with Content-Length and no Transfer-Encoding', async () => {
  await withServer(createRequestHandler(), async baseUrl => {
    const getHome = await sendHttp11Request(baseUrl, '/', 'GET');
    assert.equal(getHome.status, 200);
    assert.equal(getHome.headers['content-length'], String(getHome.body.byteLength));
    assert.equal(getHome.headers['transfer-encoding'], undefined);

    const headHome = await sendHttp11Request(baseUrl, '/', 'HEAD');
    assert.equal(headHome.status, 200);
    assert.equal(headHome.headers['content-length'], String(getHome.body.byteLength));
    assert.equal(headHome.headers['transfer-encoding'], undefined);
    assert.equal(headHome.body.byteLength, 0);

    const getOg = await sendHttp11Request(baseUrl, '/assets/og-image.png', 'GET');
    assert.equal(getOg.status, 200);
    assert.equal(getOg.headers['content-type'], 'image/png');
    assert.equal(getOg.headers['content-length'], String(getOg.body.byteLength));
    assert.equal(getOg.headers['transfer-encoding'], undefined);

    const headOg = await sendHttp11Request(baseUrl, '/assets/og-image.png', 'HEAD');
    assert.equal(headOg.status, 200);
    assert.equal(headOg.headers['content-type'], 'image/png');
    assert.equal(headOg.headers['content-length'], String(getOg.body.byteLength));
    assert.equal(headOg.headers['transfer-encoding'], undefined);
    assert.equal(headOg.body.byteLength, 0);

    for (const ogPath of ['/assets/og/cases.png', '/assets/og/ai-assistant-mcp.png']) {
      const getCaseOg = await sendHttp11Request(baseUrl, ogPath, 'GET');
      assert.equal(getCaseOg.status, 200);
      assert.equal(getCaseOg.headers['content-type'], 'image/png');
      assert.equal(getCaseOg.headers['content-length'], String(getCaseOg.body.byteLength));
      assert.equal(getCaseOg.headers['transfer-encoding'], undefined);

      const headCaseOg = await sendHttp11Request(baseUrl, ogPath, 'HEAD');
      assert.equal(headCaseOg.status, 200);
      assert.equal(headCaseOg.headers['content-type'], 'image/png');
      assert.equal(headCaseOg.headers['content-length'], String(getCaseOg.body.byteLength));
      assert.equal(headCaseOg.headers['transfer-encoding'], undefined);
      assert.equal(headCaseOg.body.byteLength, 0);
    }
  });

  await withServer(createRequestHandler({ workerFetch: async () => new Response('hello') }), async baseUrl => {
    const fallbackRes = await sendHttp11Request(baseUrl, '/fallback', 'GET');
    assert.equal(fallbackRes.status, 200);
    assert.equal(fallbackRes.headers['content-length'], '5');
    assert.equal(fallbackRes.headers['transfer-encoding'], undefined);
    assert.equal(fallbackRes.body.toString('utf8'), 'hello');
  });

  for (const status of [204, 304]) {
    await withServer(createRequestHandler({ workerFetch: async () => new Response(null, { status }) }), async baseUrl => {
      const emptyRes = await sendHttp11Request(baseUrl, `/${status}`, 'GET');
      assert.equal(emptyRes.status, status);
      assert.equal(emptyRes.headers['content-length'], undefined);
      assert.equal(emptyRes.headers['transfer-encoding'], undefined);
      assert.equal(emptyRes.body.byteLength, 0);
    });
  }
});

test('script.js manages hero demo video playback, chapters, tab switching, and reduced-motion', async () => {
  const scriptSource = await readFile(new URL('../dist/script.js', import.meta.url), 'utf8');

  const createHarness = ({ reducedMotion = false } = {}) => {
    const makeClassList = () => {
      const set = new Set();
      return {
        add: (...names) => names.forEach(n => set.add(n)),
        remove: (...names) => names.forEach(n => set.delete(n)),
        toggle: (name, force) => {
          if (force === undefined) {
            if (set.has(name)) { set.delete(name); return false; }
            set.add(name); return true;
          }
          if (force) set.add(name); else set.delete(name);
          return Boolean(force);
        },
        contains: name => set.has(name),
      };
    };

    const makeEl = (attrs = {}) => {
      const listeners = {};
      const styles = {};
      return {
        ...attrs,
        classList: makeClassList(),
        style: { setProperty: (k, v) => { styles[k] = v; }, getPropertyValue: k => styles[k] ?? '' },
        dataset: Object.fromEntries(
          Object.entries(attrs)
            .filter(([k]) => k.startsWith('data-'))
            .map(([k, v]) => [k.slice(5), v]),
        ),
        addEventListener: (type, fn) => { (listeners[type] ??= []).push(fn); },
        dispatchEvent: event => {
          for (const fn of listeners[event.type] ?? []) fn(event);
        },
        setAttribute: (k, v) => { attrs[k] = String(v); },
        getAttribute: k => attrs[k] ?? null,
        removeAttribute: k => { delete attrs[k]; },
        focus() {},
      };
    };

    let playCalls = 0;
    let pauseCalls = 0;
    const video = makeEl({ id: 'hero-demo-video', autoplay: true, paused: false, ended: false, currentTime: 0 });
    video.play = () => {
      playCalls++;
      video.paused = false;
      video.dispatchEvent({ type: 'play' });
      return Promise.resolve();
    };
    video.pause = () => {
      pauseCalls++;
      video.paused = true;
      video.dispatchEvent({ type: 'pause' });
    };

    const panelDemo = makeEl({ id: 'panel-demo', hidden: false });
    const panelLight = makeEl({ id: 'panel-theme-light', hidden: true });
    const tabDemo = makeEl({ id: 'tab-demo', 'aria-controls': 'panel-demo', 'aria-selected': 'true', 'data-analytics-tab': 'demo' });
    const tabLight = makeEl({ id: 'tab-theme-light', 'aria-controls': 'panel-theme-light', 'aria-selected': 'false', 'data-analytics-tab': 'theme_light' });
    const tablist = makeEl({ class: 'shot-tabs' });
    tablist.querySelectorAll = selector => (selector === '[role="tab"]' ? [tabDemo, tabLight] : []);

    const toggleButton = makeEl({ class: 'video-toggle', 'aria-label': 'Пауза' });
    const chapters = [
      makeEl({ 'data-start': '0', 'data-end': '6.5', 'data-analytics-chapter': 'player' }),
      makeEl({ 'data-start': '6.5', 'data-end': '14.0', 'data-analytics-chapter': 'search' }),
      makeEl({ 'data-start': '14.0', 'data-end': '20.8', 'data-analytics-chapter': 'voices' }),
      makeEl({ 'data-start': '20.8', 'data-end': '28.0', 'data-analytics-chapter': 'terms' }),
    ];
    const tracked = [];

    const byId = new Map([
      ['hero-demo-video', video],
      ['panel-demo', panelDemo],
      ['panel-theme-light', panelLight],
    ]);

    const document = {
      getElementById: id => byId.get(id) ?? null,
      querySelector: selector => {
        if (selector === '.shot-tabs') return tablist;
        if (selector === '.video-toggle') return toggleButton;
        return null;
      },
      querySelectorAll: selector => {
        if (selector === '[role="tablist"]') return [tablist];
        if (selector === '.video-chapter') return chapters;
        return [];
      },
      documentElement: { classList: makeClassList() },
    };

    const window = {
      location: { origin: ORIGIN, pathname: '/', search: '', hash: '' },
      matchMedia: query => ({ matches: query.includes('prefers-reduced-motion') ? reducedMotion : false }),
      pisaTrack: (name, value) => tracked.push([name, value]),
      setTimeout,
      clearTimeout,
    };

    class CustomEvent {
      constructor(type, init = {}) {
        this.type = type;
        this.detail = init.detail;
      }
    }

    runInNewContext(scriptSource, { document, window, navigator: {}, CustomEvent, URL });
    return { video, toggleButton, chapters, tabDemo, tabLight, panelDemo, panelLight, tracked, getCounts: () => ({ playCalls, pauseCalls }) };
  };

  const normal = createHarness({ reducedMotion: false });
  assert.equal(normal.video.paused, false);
  assert.equal(normal.toggleButton.getAttribute('aria-label'), 'Пауза');

  // Clicking chapter 2 jumps time and updates progress/active state.
  normal.chapters[1].dispatchEvent({ type: 'click' });
  assert.equal(normal.video.currentTime, 6.5);
  assert.equal(normal.chapters[0].classList.contains('is-done'), true);
  assert.equal(normal.chapters[1].classList.contains('is-active'), true);
  assert.equal(normal.chapters[1].getAttribute('aria-current'), 'true');
  assert.equal(normal.chapters[0].style.getPropertyValue('--progress'), '100.00%');

  // Mid-chapter timeupdate sets proportional --progress.
  normal.video.currentTime = 10.25;
  normal.video.dispatchEvent({ type: 'timeupdate' });
  assert.equal(normal.chapters[1].style.getPropertyValue('--progress'), '50.00%');

  // Switching hero tab away from Demo pauses video; switching back resumes.
  normal.tabLight.dispatchEvent({ type: 'click' });
  assert.equal(normal.panelDemo.hidden, true);
  assert.equal(normal.video.paused, true);

  normal.tabDemo.dispatchEvent({ type: 'click' });
  assert.equal(normal.panelDemo.hidden, false);
  assert.equal(normal.video.paused, false);

  // Explicit user pause prevents auto-resume on tab return.
  normal.toggleButton.dispatchEvent({ type: 'click' });
  assert.equal(normal.video.paused, true);
  assert.equal(normal.toggleButton.getAttribute('aria-label'), 'Воспроизвести');
  assert.equal(normal.toggleButton.classList.contains('is-paused'), true);

  normal.tabLight.dispatchEvent({ type: 'click' });
  normal.tabDemo.dispatchEvent({ type: 'click' });
  assert.equal(normal.video.paused, true);
  assert.deepEqual(normal.tracked, [
    ['demo_video_interaction', 'chapter_search'],
    ['tab_select', 'theme_light'],
    ['tab_select', 'demo'],
    ['demo_video_interaction', 'pause'],
    ['tab_select', 'theme_light'],
    ['tab_select', 'demo'],
  ]);

  // Reduced motion prevents autoplay on load.
  const reduced = createHarness({ reducedMotion: true });
  assert.equal(reduced.video.paused, true);
  assert.equal(reduced.video.autoplay, false);
  assert.equal(reduced.toggleButton.getAttribute('aria-label'), 'Воспроизвести');
  assert.equal(reduced.toggleButton.classList.contains('is-paused'), true);
});
