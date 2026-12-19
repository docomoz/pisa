import { createReadStream, realpathSync } from 'node:fs';
import { stat } from 'node:fs/promises';
import { createServer } from 'node:http';
import { fileURLToPath } from 'node:url';
import worker from '../dist/server/index.js';
import { createGa } from './ga.mjs';
import { createStatsHandler } from './stats-server.mjs';

// Caddy is the public entry point; this process only accepts local connections.
const DEFAULT_HOST = '127.0.0.1';
const DEFAULT_PORT = 4174;
const DEFAULT_DEMO_PATH = fileURLToPath(new URL('../dist/assets/demo.mp4', import.meta.url));

export function parseByteRange(rangeHeader, size) {
  if (typeof rangeHeader !== 'string' || size <= 0) return null;
  const match = rangeHeader.trim().match(/^bytes=(\d*)-(\d*)$/i);
  if (!match) return null;
  const [, startStr, endStr] = match;
  if (startStr === '' && endStr === '') return null;

  if (startStr === '') {
    const suffix = Number(endStr);
    if (!Number.isSafeInteger(suffix) || suffix <= 0) return null;
    return { start: Math.max(0, size - suffix), end: size - 1 };
  }

  const start = Number(startStr);
  const end = endStr === '' ? size - 1 : Math.min(Number(endStr), size - 1);
  if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end) || start < 0 || start >= size || end < start) {
    return null;
  }
  return { start, end };
}

export async function serveVideoFile(req, res, filePath) {
  if (req.method !== 'GET' && req.method !== 'HEAD') {
    res.writeHead(405, { Allow: 'GET, HEAD' }).end('Method not allowed');
    return;
  }

  let info;
  try {
    info = await stat(filePath);
  } catch (error) {
    if (error?.code === 'ENOENT') {
      res.writeHead(404).end('Not found');
      return;
    }
    throw error;
  }
  if (!info.isFile()) {
    res.writeHead(404).end('Not found');
    return;
  }

  const baseHeaders = {
    'Accept-Ranges': 'bytes',
    'Content-Type': 'video/mp4',
    'Cache-Control': 'public, max-age=31536000, immutable',
    'X-Content-Type-Options': 'nosniff',
  };

  let streamOptions;
  if (req.headers?.range !== undefined) {
    const rangeHeader = Array.isArray(req.headers.range) ? req.headers.range[0] : req.headers.range;
    const range = parseByteRange(rangeHeader, info.size);
    if (!range) {
      res.writeHead(416, {
        'Accept-Ranges': 'bytes',
        'Content-Range': `bytes */${info.size}`,
        'Content-Length': 0,
      });
      res.end();
      return;
    }
    res.writeHead(206, {
      ...baseHeaders,
      'Content-Range': `bytes ${range.start}-${range.end}/${info.size}`,
      'Content-Length': range.end - range.start + 1,
    });
    streamOptions = { start: range.start, end: range.end };
  } else {
    res.writeHead(200, {
      ...baseHeaders,
      'Content-Length': info.size,
    });
  }

  if (req.method === 'HEAD') {
    res.end();
    return;
  }

  await new Promise((resolveStream, rejectStream) => {
    const stream = createReadStream(filePath, streamOptions);
    const cleanup = () => stream.destroy();
    res.on('close', cleanup);
    stream.on('error', error => {
      res.off('close', cleanup);
      rejectStream(error);
    });
    stream.on('end', () => {
      res.off('close', cleanup);
      resolveStream();
    });
    stream.pipe(res);
  });
}

export function createRequestHandler({
  demoPath = DEFAULT_DEMO_PATH,
  workerFetch = request => worker.fetch(request),
  host = DEFAULT_HOST,
  port = DEFAULT_PORT,
  statsHandler = null,
  env = process.env,
} = {}) {
  const stats = statsHandler ?? createStatsHandler({
    ga: createGa({
      property: env.GA_PROPERTY,
      keyFile: env.GA_KEY_FILE || (env.GA_PROPERTY ? '/etc/pisa-ga.json' : ''),
    }),
    user: env.STATS_USER || 'pisa',
    password: env.STATS_PASSWORD || '',
  });
  return async (req, res) => {
    try {
      if (!req.url?.startsWith('/') || req.url.startsWith('//')) {
        res.writeHead(400).end('Bad request');
        return;
      }
      const { pathname } = new URL(req.url, `http://${host}:${port}`);
      if (pathname === '/stats' || pathname.startsWith('/stats/')) {
        await stats(req, res);
        return;
      }
      if (pathname === '/assets/demo.mp4') {
        await serveVideoFile(req, res, demoPath);
        return;
      }
      const forwardedHeaders = new Headers();
      for (const name of ['accept-language', 'cookie', 'user-agent']) {
        const value = req.headers?.[name];
        if (typeof value === 'string' && value) forwardedHeaders.set(name, value);
        else if (Array.isArray(value) && value.length) forwardedHeaders.set(name, value.join('; '));
      }
      const request = new Request(`http://${host}:${port}${req.url}`, { method: req.method, headers: forwardedHeaders });
      const response = await workerFetch(request);
      const body = Buffer.from(await response.arrayBuffer());
      const headers = Object.fromEntries(response.headers);
      const noBody = req.method === 'HEAD' || response.status < 200 || response.status === 204 || response.status === 304;
      if (!noBody && !response.headers.has('content-length') && !response.headers.has('transfer-encoding')) {
        headers['content-length'] = String(body.byteLength);
      }
      res.writeHead(response.status, headers);
      res.end(noBody ? undefined : body);
    } catch (error) {
      console.error('Request failed:', error);
      if (!res.headersSent) res.writeHead(500);
      res.end();
    }
  };
}

let isEntryPoint = false;
if (process.argv[1]) {
  try {
    isEntryPoint = realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url));
  } catch {
    isEntryPoint = false;
  }
}
if (isEntryPoint) {
  const port = process.env.PORT !== undefined ? Number(process.env.PORT) : DEFAULT_PORT;
  const server = createServer(createRequestHandler({ host: DEFAULT_HOST, port }));
  server.listen(port, DEFAULT_HOST, () => {
    const address = server.address();
    const listeningPort = typeof address === 'object' && address ? address.port : port;
    console.log(`Pisa site listening on ${DEFAULT_HOST}:${listeningPort}`);
  });
  for (const signal of ['SIGINT', 'SIGTERM']) {
    process.on(signal, () => server.close(() => process.exit(0)));
  }
}
