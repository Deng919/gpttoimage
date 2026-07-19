import assert from 'node:assert/strict';
import {
  mkdtempSync,
  mkdirSync,
  utimesSync,
  writeFileSync,
} from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';

import {
  isUnsupportedModelResult,
  loadDynamicModelCandidates,
  rewriteToolsList,
} from '../scripts/chatgpt-bridge-mcp-proxy.mjs';

function tempRoot(label) {
  return mkdtempSync(path.join(os.tmpdir(), `gpttoimage-${label}-`));
}

function writeCatalog(root, name, models) {
  const file = path.join(root, name);
  writeFileSync(file, JSON.stringify({ models }), 'utf8');
  return file;
}

function model(slug, priority, extra = {}) {
  return {
    slug,
    visibility: 'list',
    supported_in_api: true,
    priority,
    input_modalities: ['text'],
    ...extra,
  };
}

test('dynamic catalog filters, deduplicates, and sorts eligible text models', () => {
  const root = tempRoot('model-filter');
  const file = writeCatalog(root, 'current-model-catalog.json', [
    model('gpt-5.6-terra', 2),
    model('gpt-5.6-sol', 1, { input_modalities: ['text', 'image'] }),
    model('gpt-5.6-sol', 9),
    model('priority-missing', undefined),
    model('gpt-image-2', 0),
    model('dall-e-3', 0),
    model('codex-auto-review', 0),
    model('hidden-model', 0, { visibility: 'hide' }),
    model('non-api', 0, { supported_in_api: false }),
    model('audio-only', 0, { input_modalities: ['audio'] }),
    model('modality-unspecified', 3, { input_modalities: undefined }),
    { ...model('missing-slug', 0), slug: '' },
    null,
  ]);

  assert.deepEqual(
    loadDynamicModelCandidates({ GPTTOIMAGE_MODEL_CATALOG: file }),
    ['gpt-5.6-sol', 'gpt-5.6-terra', 'modality-unspecified', 'priority-missing'],
  );
});

test('dynamic catalog uses the newest valid catalog under CODEX_HOME', () => {
  const root = tempRoot('catalog-newest');
  const oldFile = writeCatalog(root, 'old-model-catalog.json', [model('old-model', 1)]);
  const currentFile = writeCatalog(root, 'current-model-catalog.json', [model('current-model', 1)]);
  const malformedFile = path.join(root, 'newest-model-catalog.json');
  writeFileSync(malformedFile, '{not-json', 'utf8');
  const now = Date.now() / 1000;
  utimesSync(oldFile, now - 30, now - 30);
  utimesSync(currentFile, now - 20, now - 20);
  utimesSync(malformedFile, now - 10, now - 10);

  assert.deepEqual(loadDynamicModelCandidates({ CODEX_HOME: root }), ['current-model']);
});

test('explicit catalog override must be absolute and does not fall back', () => {
  assert.throws(
    () => loadDynamicModelCandidates({ GPTTOIMAGE_MODEL_CATALOG: 'relative.json' }),
    /absolute/i,
  );

  const root = tempRoot('catalog-override');
  const file = path.join(root, 'broken.json');
  writeFileSync(file, Buffer.from([0xff, 0xfe, 0xfd]));
  assert.throws(
    () => loadDynamicModelCandidates({ GPTTOIMAGE_MODEL_CATALOG: file }),
    /valid Codex model catalog/i,
  );
});

test('missing and ineligible model catalogs fail with path-free safe errors', () => {
  const missingRoot = path.join(tempRoot('catalog-missing'), 'absent');
  assert.throws(
    () => loadDynamicModelCandidates({ CODEX_HOME: missingRoot }),
    (error) => error.message === 'No valid Codex model catalog is available.',
  );

  const root = tempRoot('catalog-empty');
  const file = writeCatalog(root, 'empty-model-catalog.json', [
    model('gpt-image-2', 1),
    model('hidden', 2, { visibility: 'hide' }),
  ]);
  assert.throws(
    () => loadDynamicModelCandidates({ GPTTOIMAGE_MODEL_CATALOG: file }),
    (error) => error.message === 'The current Codex model catalog contains no eligible chat models.'
      && !error.message.includes(root),
  );
});

test('unsupported-model detection is narrow and candidate-specific', () => {
  const result = {
    isError: true,
    content: [{
      type: 'text',
      text: "Upstream 400: The 'candidate-a' model is not supported when using Codex with a ChatGPT account.",
    }],
  };
  assert.equal(isUnsupportedModelResult(result, 'candidate-a'), true);
  assert.equal(isUnsupportedModelResult(result, 'candidate-b'), false);
  assert.equal(isUnsupportedModelResult({ ...result, isError: false }, 'candidate-a'), false);
  assert.equal(isUnsupportedModelResult({ isError: true, content: [{ type: 'text', text: 'AUTH_MISSING' }] }, 'candidate-a'), false);
});

test('tools list rewrite removes stale model default without mutating child response', () => {
  const original = {
    tools: [{
      name: 'chat',
      description: 'Chat',
      inputSchema: {
        type: 'object',
        properties: {
          prompt: { type: 'string' },
          model: { type: 'string', description: 'Defaults to gpt-5.2.' },
        },
      },
    }, { name: 'health', inputSchema: { type: 'object' } }],
  };
  const rewritten = rewriteToolsList(original);

  assert.match(rewritten.tools[0].inputSchema.properties.model.description, /dynamically selects/i);
  assert.match(rewritten.tools[0].inputSchema.properties.model.description, /used exactly/i);
  assert.doesNotMatch(rewritten.tools[0].inputSchema.properties.model.description, /gpt-5\.2/i);
  assert.equal(original.tools[0].inputSchema.properties.model.description, 'Defaults to gpt-5.2.');
  assert.deepEqual(rewritten.tools[1], original.tools[1]);
});
