import { createReadStream } from 'node:fs';
import { stat } from 'node:fs/promises';
import { createServer } from 'node:http';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import worker from '../dist/server/index.js';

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
} = {}) {
  return async (req, res) => {
    try {
      if (!req.url?.startsWith('/') || req.url.startsWith('//')) {
        res.writeHead(400).end('Bad request');
        return;
      }
      const { pathname } = new URL(req.url, `http://${host}:${port}`);
      if (pathname === '/assets/demo.mp4') {
        await serveVideoFile(req, res, demoPath);
        return;
      }
      const request = new Request(`http://${host}:${port}${req.url}`, { method: req.method });
      const response = await workerFetch(request);
      res.writeHead(response.status, Object.fromEntries(response.headers));
      res.end(Buffer.from(await response.arrayBuffer()));
    } catch (error) {
      console.error('Request failed:', error);
      if (!res.headersSent) res.writeHead(500);
      res.end();
    }
  };
}

const isEntryPoint = process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url);
if (isEntryPoint) {
  const server = createServer(createRequestHandler());
  server.listen(DEFAULT_PORT, DEFAULT_HOST, () => console.log(`Pisa site listening on ${DEFAULT_HOST}:${DEFAULT_PORT}`));
  for (const signal of ['SIGINT', 'SIGTERM']) {
    process.on(signal, () => server.close(() => process.exit(0)));
  }
}
