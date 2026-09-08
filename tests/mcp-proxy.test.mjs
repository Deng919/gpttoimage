import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import {
  copyFileSync,
  existsSync,
  mkdtempSync,
  mkdirSync,
  readFileSync,
  writeFileSync,
} from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

import {
  isUnsupportedModelResult,
  loadDynamicModelCandidates,
  rewriteToolsList,
} from '../scripts/chatgpt-bridge-mcp-proxy.mjs';

const testDirectory = path.dirname(fileURLToPath(import.meta.url));
const proxyPath = path.resolve(testDirectory, '..', 'scripts', 'chatgpt-bridge-mcp-proxy.mjs');
const fakeCliPath = path.resolve(testDirectory, 'fixtures', 'fake-dynamic-mcp.mjs');
const fakePoolRunnerPath = path.resolve(testDirectory, 'fixtures', 'fake-pool-runner.ps1');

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

function readCapture(pathname) {
  if (!existsSync(pathname)) return [];
  return readFileSync(pathname, 'utf8').trim().split(/\r?\n/).filter(Boolean).map((line) => JSON.parse(line));
}

async function startProxy({ models = [model('gpt-5-working-model', 1)], childFlags = [], cliPath = fakeCliPath } = {}) {
  const root = tempRoot('proxy-process');
  const catalogPath = writeCatalog(root, 'active-model-catalog.json', models);
  const capturePath = path.join(root, 'capture.jsonl');
  const child = spawn(process.execPath, [
    proxyPath,
    '--cli',
    cliPath,
    '--pool-runner',
    fakePoolRunnerPath,
    '--account-directory',
    root,
    '--runtime-root',
    path.join(root, 'runtime'),
    ...childFlags.map((flag) => `--child-arg=${flag}`),
  ], {
    windowsHide: true,
    stdio: ['pipe', 'pipe', 'pipe'],
    env: {
      ...process.env,
      GPTTOIMAGE_MODEL_CATALOG: catalogPath,
      GPTTOIMAGE_FAKE_CAPTURE: capturePath,
    },
  });
  const pending = new Map();
  const seen = [];
  let nextId = 1;
  let stderr = '';
  child.stderr.setEncoding('utf8');
  child.stderr.on('data', (chunk) => { stderr += chunk; });
  const lines = readline.createInterface({ input: child.stdout });
  lines.on('line', (line) => {
    const message = JSON.parse(line);
    seen.push(message);
    if (!pending.has(message.id)) return;
    const request = pending.get(message.id);
    pending.delete(message.id);
    clearTimeout(request.timer);
    request.resolve(message);
  });
  child.on('exit', (code) => {
    for (const request of pending.values()) {
      clearTimeout(request.timer);
      request.reject(new Error(`proxy exited with ${code}; stderr=${stderr}`));
    }
    pending.clear();
  });

  function request(method, params = {}, id = nextId++) {
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        pending.delete(id);
        reject(new Error(`request ${String(id)} timed out; stderr=${stderr}`));
      }, 3000);
      pending.set(id, { resolve, reject, timer });
      child.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', id, method, params })}\n`);
    });
  }

  return {
    root,
    catalogPath,
    capturePath,
    child,
    request,
    notify(method, params = {}) {
      child.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', method, params })}\n`);
    },
    calls() {
      return readCapture(capturePath).filter((item) => item.kind === 'tool');
    },
    notifications() {
      return readCapture(capturePath).filter((item) => item.kind === 'notification');
    },
    seen,
    stderr: () => stderr,
    async close() {
      lines.close();
      child.stdin.end();
      if (child.exitCode === null) await new Promise((resolve) => child.once('exit', resolve));
    },
  };
}

test('dynamic catalog filters, deduplicates, and sorts eligible text models', () => {
  const root = tempRoot('model-filter');
  const file = writeCatalog(root, 'current-model-catalog.json', [
    model('gpt-5.6-terra', 2),
    model('gpt-5.6-sol', 1, { input_modalities: ['text', 'image'] }),
    model('gpt-5.6-sol', 9),
    model('gpt-5-priority-missing', undefined),
    model('gpt-image-2', 0),
    model('dall-e-3', 0),
    model('codex-auto-review', 0),
    model('gpt-5-hidden-model', 0, { visibility: 'hide' }),
    model('gpt-5-non-api', 0, { supported_in_api: false }),
    model('gpt-5-audio-only', 0, { input_modalities: ['audio'] }),
    model('gpt-5-modality-unspecified', 3, { input_modalities: undefined }),
    model('deepseek-v4-flash', 0),
    { ...model('missing-slug', 0), slug: '' },
    null,
  ]);

  assert.deepEqual(
    loadDynamicModelCandidates({ GPTTOIMAGE_MODEL_CATALOG: file }),
    ['gpt-5.6-sol', 'gpt-5.6-terra', 'gpt-5-modality-unspecified', 'gpt-5-priority-missing'],
  );
});

test('dynamic catalog reads models_cache and ignores unrelated provider catalogs', () => {
  const root = tempRoot('catalog-source');
  writeCatalog(root, 'models_cache.json', [model('gpt-5-current-model', 1)]);
  writeCatalog(root, 'cc-switch-model-catalog.json', [model('deepseek-v4-flash', 1)]);

  assert.deepEqual(loadDynamicModelCandidates({ CODEX_HOME: root }), ['gpt-5-current-model']);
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
    /valid Codex OpenAI model cache/i,
  );
});

test('missing and ineligible model catalogs fail with path-free safe errors', () => {
  const missingRoot = path.join(tempRoot('catalog-missing'), 'absent');
  assert.throws(
    () => loadDynamicModelCandidates({ CODEX_HOME: missingRoot }),
    (error) => error.message.includes('No valid Codex OpenAI model cache'),
  );

  const root = tempRoot('catalog-empty');
  const file = writeCatalog(root, 'empty-model-catalog.json', [
    model('gpt-image-2', 1),
    model('gpt-5-hidden', 2, { visibility: 'hide' }),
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
    }, {
      name: 'generate_image',
      description: 'Image',
      inputSchema: { type: 'object', properties: { out: { type: 'string' } }, required: ['prompt'] },
    }, { name: 'health', description: 'Health', inputSchema: { type: 'object' } }],
  };
  const rewritten = rewriteToolsList(original);

  assert.match(rewritten.tools[0].inputSchema.properties.model.description, /selects an OpenAI text model/i);
  assert.match(rewritten.tools[0].inputSchema.properties.model.description, /used exactly/i);
  assert.doesNotMatch(rewritten.tools[0].inputSchema.properties.model.description, /gpt-5\.2/i);
  assert.equal(original.tools[0].inputSchema.properties.model.description, 'Defaults to gpt-5.2.');
  assert.deepEqual(rewritten.tools[1].inputSchema.required, ['prompt', 'out']);
  assert.deepEqual(original.tools[1].inputSchema.required, ['prompt']);
  assert.match(rewritten.tools[2].description, /Cockpit pool/i);
});

test('automatic chat retries only unsupported candidates and preserves arguments', async (t) => {
  const client = await startProxy({
    models: [model('gpt-5-unsupported-first', 1), model('gpt-5-working-second', 2)],
  });
  t.after(() => client.close());
  const message = await client.request('tools/call', {
    name: 'chat',
    arguments: {
      prompt: 'hello',
      system: 'brief',
      attachments: ['note.md'],
      future: 7,
    },
  });
  const payload = JSON.parse(message.result.content[0].text);
  assert.equal(payload.model, 'gpt-5-working-second');
  assert.deepEqual(payload.args, {
    prompt: 'hello',
    system: 'brief',
    attachments: ['note.md'],
    future: 7,
    model: 'gpt-5-working-second',
  });
  assert.deepEqual(client.calls().map((call) => call.args.model), ['gpt-5-unsupported-first', 'gpt-5-working-second']);
});

test('explicit model is forwarded exactly and never retried', async (t) => {
  const client = await startProxy({ models: [model('gpt-5-working-auto', 1)] });
  t.after(() => client.close());
  const message = await client.request('tools/call', {
    name: 'chat',
    arguments: { prompt: 'hello', model: 'unsupported-explicit' },
  });
  assert.equal(message.result.isError, true);
  assert.match(message.result.content[0].text, /unsupported-explicit/);
  assert.deepEqual(client.calls().map((call) => call.args.model), ['unsupported-explicit']);
});

test('ordinary automatic chat errors do not retry', async (t) => {
  const client = await startProxy({ models: [model('gpt-5-auth-error', 1), model('gpt-5-working-second', 2)] });
  t.after(() => client.close());
  const message = await client.request('tools/call', {
    name: 'chat',
    arguments: { prompt: 'hello' },
  });
  assert.equal(message.result.isError, true);
  assert.match(message.result.content[0].text, /AUTH_MISSING/);
  assert.deepEqual(client.calls().map((call) => call.args.model), ['gpt-5-auth-error']);
});

test('all unsupported automatic candidates produce one safe exhausted result', async (t) => {
  const client = await startProxy({
    models: [model('gpt-5-unsupported-first', 1), model('gpt-5-unsupported-second', 2)],
  });
  t.after(() => client.close());
  const message = await client.request('tools/call', {
    name: 'chat',
    arguments: { prompt: 'hello' },
  });
  assert.equal(message.result.isError, true);
  assert.equal(message.result.content[0].text, 'No dynamically selected chat model was accepted (2 candidate(s) were rejected as unsupported).');
  assert.deepEqual(client.calls().map((call) => call.args.model), ['gpt-5-unsupported-first', 'gpt-5-unsupported-second']);
});

test('explicit model bypasses a broken automatic model catalog', async (t) => {
  const client = await startProxy();
  t.after(() => client.close());
  writeFileSync(client.catalogPath, '{broken-json', 'utf8');
  const message = await client.request('tools/call', {
    name: 'chat',
    arguments: { prompt: 'hello', model: 'explicit-working' },
  });
  assert.equal(JSON.parse(message.result.content[0].text).model, 'explicit-working');
  assert.deepEqual(client.calls().map((call) => call.args.model), ['explicit-working']);
});

test('catalog is re-read before every automatic chat call', async (t) => {
  const client = await startProxy({ models: [model('gpt-5-first-model', 1)] });
  t.after(() => client.close());
  const first = await client.request('tools/call', { name: 'chat', arguments: { prompt: 'first' } });
  writeFileSync(client.catalogPath, JSON.stringify({ models: [model('gpt-5-second-model', 1)] }), 'utf8');
  const second = await client.request('tools/call', { name: 'chat', arguments: { prompt: 'second' } });
  assert.equal(JSON.parse(first.result.content[0].text).model, 'gpt-5-first-model');
  assert.equal(JSON.parse(second.result.content[0].text).model, 'gpt-5-second-model');
});

test('tools list is rewritten while health and image calls use the account pool', async (t) => {
  const client = await startProxy();
  t.after(() => client.close());
  const listed = await client.request('tools/list');
  const chat = listed.result.tools.find((tool) => tool.name === 'chat');
  assert.match(chat.inputSchema.properties.model.description, /selects an OpenAI text model/i);
  assert.match(chat.inputSchema.properties.model.description, /used exactly/i);
  assert.doesNotMatch(chat.inputSchema.properties.model.description, /gpt-5\.2/i);
  const imageTool = listed.result.tools.find((tool) => tool.name === 'generate_image');
  assert.equal(imageTool.inputSchema.required.includes('out'), true);

  const health = await client.request('tools/call', { name: 'health', arguments: { probe: 1 } });
  const image = await client.request('tools/call', { name: 'generate_image', arguments: { prompt: 'fox', future: true } });
  assert.deepEqual(JSON.parse(health.result.content[0].text), { name: 'health', args: { probe: 1 } });
  assert.deepEqual(JSON.parse(image.result.content[0].text), { name: 'generate_image', args: { prompt: 'fox', future: true } });
});

test('missing automatic catalog fails safely without calling child chat', async (t) => {
  const client = await startProxy();
  t.after(() => client.close());
  writeFileSync(client.catalogPath, '{broken-json', 'utf8');
  const message = await client.request('tools/call', { name: 'chat', arguments: { prompt: 'hello' } });
  assert.equal(message.result.isError, true);
  assert.match(message.result.content[0].text, /model cache/i);
  assert.equal(client.calls().length, 0);
  assert.doesNotMatch(message.result.content[0].text, /proxy-process|\.json/i);
});

test('concurrent requests preserve numeric and string client IDs out of order', async (t) => {
  const client = await startProxy({ models: [model('gpt-5-working-model', 1)] });
  t.after(() => client.close());
  const slow = client.request('tools/call', { name: 'chat', arguments: { prompt: 'slow request' } }, 'slow-id');
  const fast = client.request('tools/call', { name: 'chat', arguments: { prompt: 'fast request' } }, 42);
  const [slowMessage, fastMessage] = await Promise.all([slow, fast]);
  assert.equal(slowMessage.id, 'slow-id');
  assert.equal(fastMessage.id, 42);
  assert.equal(client.seen[0].id, 42);
});

test('notifications are forwarded and child diagnostics never enter protocol stdout', async (t) => {
  const client = await startProxy({ childFlags: ['--stderr'] });
  t.after(() => client.close());
  client.notify('notifications/initialized', { ready: true });
  await client.request('tools/list');
  assert.deepEqual(client.notifications(), [{ kind: 'notification', method: 'notifications/initialized', params: { ready: true } }]);
  assert.match(client.stderr(), /fake child diagnostic/);
  assert.equal(client.seen.every((message) => message.jsonrpc === '2.0'), true);
});

test('multibyte child diagnostics are bounded to 8192 UTF-8 bytes', async (t) => {
  const client = await startProxy({ childFlags: ['--unicode-stderr'] });
  t.after(() => client.close());
  await client.request('tools/list');
  assert.ok(Buffer.byteLength(client.stderr(), 'utf8') <= 8192);
});

test('Bridge CLI paths with spaces and non-ASCII characters are supported', async (t) => {
  const root = tempRoot('含 空格');
  const directory = path.join(root, '子 目录');
  mkdirSync(directory, { recursive: true });
  const copiedCli = path.join(directory, 'fake bridge.mjs');
  copyFileSync(fakeCliPath, copiedCli);
  const client = await startProxy({ cliPath: copiedCli });
  t.after(() => client.close());
  const message = await client.request('tools/call', { name: 'health', arguments: {} });
  assert.equal(JSON.parse(message.result.content[0].text).name, 'health');
});

test('child exit rejects a pending client request with a generic protocol error', async (t) => {
  const client = await startProxy({ childFlags: ['--exit-on-list'] });
  t.after(() => client.close());
  const message = await client.request('tools/list');
  assert.equal(message.error.code, -32000);
  assert.match(message.error.message, /Bridge MCP process exited unexpectedly/);
});
