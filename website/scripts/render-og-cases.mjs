import { spawnSync } from 'node:child_process';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { CASE_OG_CARDS } from '../content/cases/og.mjs';

const websiteRoot = fileURLToPath(new URL('../', import.meta.url));
const distDir = path.join(websiteRoot, 'dist');
const rendererScript = path.join(websiteRoot, 'scripts/render-og-image.swift');

const manifest = CASE_OG_CARDS.map(card => ({
  screenshot: path.join(distDir, card.screenshot),
  output: path.join(distDir, card.output),
  kicker: card.kicker,
  title: card.title,
  subtitle: card.subtitle,
  footerUrl: card.footerUrl,
  footerNote: card.footerNote,
}));

const tempDir = await mkdtemp(path.join(tmpdir(), 'pisa-og-cases-'));
const manifestPath = path.join(tempDir, 'manifest.json');
try {
  await writeFile(manifestPath, JSON.stringify(manifest, null, 2), 'utf8');
  const result = spawnSync('swift', [rendererScript, '--manifest', manifestPath], {
    cwd: websiteRoot,
    stdio: 'inherit',
  });
  if (result.error) throw result.error;
  if (result.status !== 0) process.exit(result.status ?? 1);
} finally {
  await rm(tempDir, { recursive: true, force: true });
}
