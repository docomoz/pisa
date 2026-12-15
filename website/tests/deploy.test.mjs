import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

function parseSiteBlocks(config) {
  const blocks = [];
  let index = 0;
  while (index < config.length) {
    const open = config.indexOf('{', index);
    if (open === -1) break;
    const header = config.slice(index, open).trim();
    let depth = 1;
    let cursor = open + 1;
    while (cursor < config.length && depth > 0) {
      if (config[cursor] === '{') depth++;
      else if (config[cursor] === '}') depth--;
      cursor++;
    }
    assert.equal(depth, 0, `Unclosed block for ${header}`);
    blocks.push({
      hosts: header.split(',').map(host => host.trim()),
      body: config.slice(open + 1, cursor - 1),
    });
    index = cursor;
  }
  return blocks;
}

test('legacy domains redirect to the canonical site with path and query preserved', async () => {
  const config = await readFile(new URL('../deploy/Caddyfile', import.meta.url), 'utf8');
  const blocks = parseSiteBlocks(config);
  const redirectBlock = blocks.find(block => /\bredir\s+https:\/\/getpisa\.app\{uri\}\s+permanent\b/.test(block.body));
  assert.ok(redirectBlock, 'redirect must retain the full request URI');
  assert.ok(redirectBlock.hosts.includes('www.getpisa.app'));
  assert.ok(redirectBlock.hosts.includes('pisya.app'));
  assert.ok(redirectBlock.hosts.includes('www.pisya.app'));
});

test('Caddyfile configures RSA 2048 certificates for canonical and redirect blocks', async () => {
  const config = await readFile(new URL('../deploy/Caddyfile', import.meta.url), 'utf8');
  const blocks = parseSiteBlocks(config);
  const canonicalBlock = blocks.find(block => block.hosts.includes('getpisa.app'));
  const redirectBlock = blocks.find(block => block.hosts.includes('www.getpisa.app'));
  assert.ok(canonicalBlock, 'Expected getpisa.app site block');
  assert.ok(redirectBlock, 'Expected redirect site block');
  assert.match(canonicalBlock.body, /\btls\s*\{\s*key_type\s+rsa2048\s*\}/);
  assert.match(redirectBlock.body, /\btls\s*\{\s*key_type\s+rsa2048\s*\}/);
  assert.ok(redirectBlock.hosts.includes('pisya.app'));
  assert.ok(redirectBlock.hosts.includes('www.pisya.app'));
});
