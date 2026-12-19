import { readFile, writeFile, mkdir, copyFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { measurementIdFromConfig } from './analytics-config.mjs';
import { renderCases } from './render-cases.mjs';
import { CASE_OG_CARDS } from '../content/cases/og.mjs';
import { CASE_OG_CARDS_EN, EN_HOME_OG_CARD } from '../content/cases/en/og.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const publicFiles = {
  '/index.html': 'text/html; charset=utf-8',
  '/privacy/index.html': 'text/html; charset=utf-8',
  '/ru/index.html': 'text/html; charset=utf-8',
  '/ru/privacy/index.html': 'text/html; charset=utf-8',
  '/style.css': 'text/css; charset=utf-8',
  '/script.js': 'application/javascript; charset=utf-8',
  '/analytics.js': 'application/javascript; charset=utf-8',
  '/assets/mark.svg': 'image/svg+xml',
  '/assets/favicon.svg': 'image/svg+xml',
  '/assets/mark-header.svg': 'image/svg+xml',
  '/assets/meeting.png': 'image/png',
  '/assets/meeting-dark.png': 'image/png',
  '/assets/search.png': 'image/png',
  '/assets/speaker-filter.png': 'image/png',
  '/assets/speaker-labeling.png': 'image/png',
  '/assets/term-labeling.png': 'image/png',
  '/assets/settings-voices.png': 'image/png',
  '/assets/settings-dictionary.png': 'image/png',
  '/assets/settings-mcp.png': 'image/png',
  '/assets/settings-recording.png': 'image/png',
  '/assets/settings-storage.png': 'image/png',
  '/assets/welcome.png': 'image/png',
  '/assets/og-image.png': 'image/png',
  '/assets/en/meeting.png': 'image/png',
  '/assets/en/meeting-dark.png': 'image/png',
  '/assets/en/search.png': 'image/png',
  '/assets/en/speaker-labeling.png': 'image/png',
  '/assets/en/term-labeling.png': 'image/png',
  '/assets/en/settings-mcp.png': 'image/png',
  '/assets/en/settings-recording.png': 'image/png',
  [`/${EN_HOME_OG_CARD.output}`]: 'image/png',
  ...Object.fromEntries(CASE_OG_CARDS.map(card => [`/${card.output}`, 'image/png'])),
  ...Object.fromEntries(CASE_OG_CARDS_EN.map(card => [`/${card.output}`, 'image/png'])),
};
const generatedFiles = await renderCases({ root });
const allPublicFiles = { ...publicFiles, ...generatedFiles };
const assets = {};
const analyticsConfig = JSON.parse(await readFile(path.join(root, 'analytics.json'), 'utf8'));
const measurementId = measurementIdFromConfig(analyticsConfig);
for (const [name, type] of Object.entries(allPublicFiles)) {
  let data = await readFile(path.join(root, 'dist', name.slice(1)));
  if (name.endsWith('.html') && measurementId) {
    data = Buffer.from(data.toString('utf8').replace('</head>', `  <meta name="pisa-ga-measurement-id" content="${measurementId}">\n</head>`));
  }
  assets[name] = { type, data: data.toString('base64') };
}
const source = await readFile(path.join(root, 'worker/index.js'), 'utf8');
await mkdir(path.join(root, 'dist/server'), { recursive: true });
await mkdir(path.join(root, 'dist/.openai'), { recursive: true });
await writeFile(path.join(root, 'dist/server/index.js'), `const ASSETS = ${JSON.stringify(assets)};\n${source}`);
try {
  await copyFile(path.join(root, '.openai/hosting.json'), path.join(root, 'dist/.openai/hosting.json'));
} catch (error) {
  if (error.code !== 'ENOENT') throw error;
}
console.log(`Built Pisa website Worker (GA4: ${measurementId || 'disabled'})`);
