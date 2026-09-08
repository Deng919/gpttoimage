import {
  existsSync,
  readFileSync,
} from 'node:fs';
import { spawn } from 'node:child_process';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';

const MODEL_DESCRIPTION = 'Optional upstream model id. When omitted, gpttoimage selects an OpenAI text model from Codex models_cache.json (or GPTTOIMAGE_MODEL_CATALOG). Unrelated provider catalogs are ignored. An explicitly supplied model is used exactly and is never replaced.';

function compareOrdinal(left, right) {
  if (left < right) return -1;
  if (left > right) return 1;
  return 0;
}

function readCatalog(pathname) {
  try {
    const bytes = readFileSync(pathname);
    const text = new TextDecoder('utf-8', { fatal: true }).decode(bytes);
    const document = JSON.parse(text);
    if (!document || typeof document !== 'object' || !Array.isArray(document.models)) return null;
    return {
      path: pathname,
      models: document.models,
    };
  } catch {
    return null;
  }
}

function resolveCatalogs(env) {
  const override = env.GPTTOIMAGE_MODEL_CATALOG;
  if (override) {
    if (!path.isAbsolute(override)) {
      throw new Error('Model catalog override must be an absolute path.');
    }
    const catalog = readCatalog(override);
    if (!catalog) throw new Error('No valid Codex OpenAI model cache is available.');
    return [catalog];
  }

  const codexHome = env.CODEX_HOME
    || path.join(env.USERPROFILE || os.homedir(), '.codex');
  // Provider-specific *-model-catalog.json files are not ChatGPT model discovery.
  const catalog = readCatalog(path.join(codexHome, 'models_cache.json'));
  return catalog ? [catalog] : [];
}

function isEligibleTextModel(entry) {
  if (!entry || typeof entry !== 'object') return false;
  if (typeof entry.slug !== 'string' || entry.slug.trim() === '') return false;
  // A text/API flag alone says nothing about the serving provider.
  if (!/^(?:gpt-\d|o\d)/.test(entry.slug)) return false;
  if (entry.visibility !== 'list' || entry.supported_in_api !== true) return false;
  if (Object.hasOwn(entry, 'input_modalities')) {
    if (!Array.isArray(entry.input_modalities) || !entry.input_modalities.includes('text')) return false;
  }
  if (/^(?:gpt-image-|dall-e-)/i.test(entry.slug)) return false;
  if (entry.slug === 'codex-auto-review') return false;
  return true;
}

function compareModelPriority(left, right) {
  const leftPriority = Number.isFinite(left.priority) ? left.priority : Number.POSITIVE_INFINITY;
  const rightPriority = Number.isFinite(right.priority) ? right.priority : Number.POSITIVE_INFINITY;
  return leftPriority - rightPriority || compareOrdinal(left.slug, right.slug);
}

export function loadDynamicModelCandidates(env = process.env) {
  const catalogs = resolveCatalogs(env);
  if (catalogs.length === 0) {
    throw new Error('No valid Codex OpenAI model cache (models_cache.json) is available. Refresh it by signing into Codex with ChatGPT, or explicitly specify a supported model.');
  }

  const seen = new Set();
  const candidates = catalogs[0].models
    .filter(isEligibleTextModel)
    .sort(compareModelPriority)
    .map((entry) => entry.slug)
    .filter((slug) => {
      if (seen.has(slug)) return false;
      seen.add(slug);
      return true;
    });

  if (candidates.length === 0) {
    throw new Error('The current Codex model catalog contains no eligible chat models.');
  }
  return candidates;
}

export function isUnsupportedModelResult(result, model) {
  if (result?.isError !== true) return false;
  const text = (result.content || [])
    .filter((item) => item?.type === 'text' && typeof item.text === 'string')
    .map((item) => item.text)
    .join('\n');
  return text.includes(`The '${model}' model is not supported when using Codex with a ChatGPT account.`);
}

export function rewriteToolsList(result) {
  const clone = structuredClone(result);
  const chat = clone?.tools?.find((tool) => tool?.name === 'chat');
  const model = chat?.inputSchema?.properties?.model;
  if (model) model.description = MODEL_DESCRIPTION;
  for (const tool of clone?.tools ?? []) {
    const poolNote = 'Uses a freshly selected account from the configured Cockpit account pool for each call.';
    tool.description = `${tool.description || ''} ${poolNote}`.trim();
    if (tool.name === 'generate_image') {
      tool.inputSchema ??= { type: 'object', properties: {} };
      tool.inputSchema.properties ??= {};
      tool.inputSchema.properties.out ??= { type: 'string' };
      tool.inputSchema.required = [...new Set([...(tool.inputSchema.required ?? []), 'out'])];
      tool.inputSchema.properties.out.description = 'Required absolute path for a new PNG file. Existing files are not overwritten.';
    }
    if (tool.name === 'health') {
      tool.description = 'Check credential loading/refresh for an account selected from the configured Cockpit pool. Does not generate an image or verify image quota.';
    }
  }
  return clone;
}

export function callPoolTool(cli, request, env = process.env, {
  poolRunnerPath,
  accountDirectory,
  runtimeRoot,
} = {}) {
  return new Promise((resolve) => {
    const powershell = path.join(env.SystemRoot || 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
    const argumentsList = [
      '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
      '-File', poolRunnerPath,
      '-BridgeCliPath', cli,
      '-NodePath', process.execPath,
      '-AccountDirectory', accountDirectory,
      '-RuntimeRoot', runtimeRoot,
    ];
    const worker = spawn(powershell, argumentsList, {
      windowsHide: true,
      shell: false,
      stdio: ['pipe', 'pipe', 'pipe'],
      env,
    });
    let stdout = '';
    const failure = {
      isError: true,
      content: [{ type: 'text', text: 'Account pool worker failed. No fallback login was used.' }],
    };
    worker.stdout.setEncoding('utf8');
    worker.stdout.on('data', (chunk) => { stdout += chunk; });
    worker.stderr.resume();
    worker.stdin.on('error', () => {});
    worker.on('error', () => resolve(failure));
    worker.on('close', (code) => {
      try {
        resolve(code === 0 ? JSON.parse(stdout.trim()) : failure);
      } catch {
        resolve(failure);
      }
    });
    worker.stdin.end(JSON.stringify(request.params));
  });
}

function parseArguments(argv, env = process.env) {
  let cli = '';
  let poolRunnerPath = env.GPTTOIMAGE_POOL_RUNNER || '';
  let accountDirectory = env.GPTTOIMAGE_ACCOUNT_DIRECTORY || 'D:\\CodexTools\\codexID';
  let runtimeRoot = env.GPTTOIMAGE_RUNTIME_ROOT
    || path.join(env.LOCALAPPDATA || path.join(env.USERPROFILE || os.homedir(), 'AppData', 'Local'), 'gpttoimage', 'session-runtime');
  const childArgs = [];
  for (let index = 0; index < argv.length; index += 1) {
    const argument = argv[index];
    if (argument === '--cli') {
      cli = argv[index + 1] || '';
      index += 1;
    } else if (argument.startsWith('--cli=')) {
      cli = argument.slice('--cli='.length);
    } else if (argument === '--pool-runner') {
      poolRunnerPath = argv[index + 1] || '';
      index += 1;
    } else if (argument.startsWith('--pool-runner=')) {
      poolRunnerPath = argument.slice('--pool-runner='.length);
    } else if (argument === '--account-directory') {
      accountDirectory = argv[index + 1] || '';
      index += 1;
    } else if (argument.startsWith('--account-directory=')) {
      accountDirectory = argument.slice('--account-directory='.length);
    } else if (argument === '--runtime-root') {
      runtimeRoot = argv[index + 1] || '';
      index += 1;
    } else if (argument.startsWith('--runtime-root=')) {
      runtimeRoot = argument.slice('--runtime-root='.length);
    } else if (argument.startsWith('--child-arg=')) {
      childArgs.push(argument.slice('--child-arg='.length));
    } else {
      throw new Error(`Unknown proxy argument: ${argument}`);
    }
  }
  if (!cli) throw new Error('Missing required --cli argument.');
  if (!path.isAbsolute(cli)) throw new Error('Bridge CLI path must be absolute.');
  if (!existsSync(cli)) throw new Error('Bridge CLI was not found.');
  if (!poolRunnerPath) throw new Error('Missing required --pool-runner argument.');
  if (!path.isAbsolute(poolRunnerPath)) throw new Error('Account pool runner path must be absolute.');
  if (!existsSync(poolRunnerPath)) throw new Error('Account pool runner was not found.');
  if (!path.isAbsolute(accountDirectory)) throw new Error('Account directory must be absolute.');
  if (!path.isAbsolute(runtimeRoot)) throw new Error('Runtime root must be absolute.');
  return { cli, childArgs, poolRunnerPath, accountDirectory, runtimeRoot };
}

function withModel(message, model) {
  const clone = structuredClone(message);
  clone.params = clone.params && typeof clone.params === 'object' ? clone.params : {};
  clone.params.arguments = clone.params.arguments && typeof clone.params.arguments === 'object'
    ? clone.params.arguments
    : {};
  clone.params.arguments.model = model;
  return clone;
}

function dynamicCatalogError(message) {
  return {
    isError: true,
    content: [{ type: 'text', text: `Dynamic chat model selection failed: ${message}` }],
  };
}

function exhaustedModelsError(count) {
  return {
    isError: true,
    content: [{
      type: 'text',
      text: `No dynamically selected chat model was accepted (${count} candidate(s) were rejected as unsupported).`,
    }],
  };
}

function protocolProcessError() {
  return {
    code: -32000,
    message: 'Bridge MCP process exited unexpectedly.',
  };
}

export function startMcpProxy({
  cli,
  childArgs = [],
  env = process.env,
  input = process.stdin,
  output = process.stdout,
  errorOutput = process.stderr,
  poolRunner = callPoolTool,
  poolOptions,
} = {}) {
  const child = spawn(process.execPath, [cli, ...childArgs, 'mcp'], {
    windowsHide: true,
    shell: false,
    stdio: ['pipe', 'pipe', 'pipe'],
    env,
  });
  const pending = new Map();
  let nextChildId = 1;
  let shuttingDown = false;
  let stderrBytes = 0;
  const stderrLimit = 8192;

  function writeClient(message) {
    output.write(`${JSON.stringify(message)}\n`);
  }

  function sendContext(context, request) {
    const childId = `gpttoimage-${nextChildId++}`;
    pending.set(childId, context);
    if (request.method === 'tools/call') {
      Promise.resolve(poolRunner(cli, request, env, poolOptions)).then((result) => {
        handleChildMessage({ jsonrpc: '2.0', id: childId, result });
      }).catch(() => {
        handleChildMessage({
          jsonrpc: '2.0',
          id: childId,
          result: {
            isError: true,
            content: [{ type: 'text', text: 'Account pool dispatch failed.' }],
          },
        });
      });
      return;
    }
    child.stdin.write(`${JSON.stringify({ ...request, id: childId })}\n`);
  }

  function retryContext(context) {
    const candidate = context.candidates[context.candidateIndex];
    sendContext(context, withModel(context.originalRequest, candidate));
  }

  function handleClientMessage(message) {
    if (!message || typeof message !== 'object') {
      writeClient({ jsonrpc: '2.0', id: null, error: { code: -32600, message: 'Invalid JSON-RPC request.' } });
      return;
    }
    if (!Object.hasOwn(message, 'id')) {
      child.stdin.write(`${JSON.stringify(message)}\n`);
      return;
    }
    if (typeof message.method !== 'string') {
      child.stdin.write(`${JSON.stringify(message)}\n`);
      return;
    }

    const context = {
      originalId: message.id,
      method: message.method,
      originalRequest: structuredClone(message),
    };
    const isChat = message.method === 'tools/call' && message.params?.name === 'chat';
    const argumentsObject = message.params?.arguments;
    const explicitModel = argumentsObject
      && typeof argumentsObject === 'object'
      && Object.hasOwn(argumentsObject, 'model');
    if (isChat && !explicitModel) {
      try {
        context.candidates = loadDynamicModelCandidates(env);
        context.candidateIndex = 0;
      } catch (error) {
        writeClient({
          jsonrpc: message.jsonrpc || '2.0',
          id: message.id,
          result: dynamicCatalogError(error instanceof Error ? error.message : 'Unknown model catalog error.'),
        });
        return;
      }
      retryContext(context);
      return;
    }
    sendContext(context, message);
  }

  function handleChildMessage(message) {
    if (!message || typeof message !== 'object' || !Object.hasOwn(message, 'id')) {
      if (message && typeof message === 'object') writeClient(message);
      return;
    }
    const context = pending.get(message.id);
    if (!context) {
      writeClient(message);
      return;
    }
    pending.delete(message.id);

    if (context.candidates) {
      const candidate = context.candidates[context.candidateIndex];
      if (isUnsupportedModelResult(message.result, candidate)) {
        context.candidateIndex += 1;
        if (context.candidateIndex < context.candidates.length) {
          retryContext(context);
          return;
        }
        message.result = exhaustedModelsError(context.candidates.length);
      }
    }
    if (context.method === 'tools/list' && message.result) {
      message.result = rewriteToolsList(message.result);
    }
    if (context.candidates && message.result && !message.result.isError) {
      message.result._meta = {
        ...message.result._meta,
        gpttoimage: {
          selected_model: context.candidates[context.candidateIndex],
          selection: 'codex_openai_model_cache',
        },
      };
    }
    writeClient({ ...message, id: context.originalId });
  }

  const clientLines = readline.createInterface({ input });
  const childLines = readline.createInterface({ input: child.stdout });
  clientLines.on('line', (line) => {
    try {
      handleClientMessage(JSON.parse(line));
    } catch {
      writeClient({ jsonrpc: '2.0', id: null, error: { code: -32700, message: 'Invalid JSON.' } });
    }
  });
  childLines.on('line', (line) => {
    try {
      handleChildMessage(JSON.parse(line));
    } catch {
      // Non-protocol child stdout is intentionally ignored.
    }
  });
  child.stderr.setEncoding('utf8');
  child.stderr.on('data', (chunk) => {
    const remaining = stderrLimit - stderrBytes;
    if (remaining <= 0) return;
    let safeChunk = '';
    let safeBytes = 0;
    for (const character of String(chunk)) {
      const characterBytes = Buffer.byteLength(character, 'utf8');
      if (safeBytes + characterBytes > remaining) break;
      safeChunk += character;
      safeBytes += characterBytes;
    }
    stderrBytes += safeBytes;
    if (safeChunk) errorOutput.write(safeChunk);
  });

  clientLines.on('close', () => {
    shuttingDown = true;
    child.stdin.end();
  });
  child.on('error', () => {
    for (const context of pending.values()) {
      writeClient({ jsonrpc: '2.0', id: context.originalId, error: protocolProcessError() });
    }
    pending.clear();
  });
  child.on('exit', (code) => {
    childLines.close();
    if (!shuttingDown) {
      for (const context of pending.values()) {
        writeClient({ jsonrpc: '2.0', id: context.originalId, error: protocolProcessError() });
      }
      pending.clear();
      clientLines.close();
      input.pause?.();
    }
    process.exitCode = shuttingDown ? (code ?? 0) : (code || 1);
  });

  for (const signal of ['SIGINT', 'SIGTERM']) {
    process.once(signal, () => {
      shuttingDown = true;
      child.kill(signal);
    });
  }
  return child;
}

function main() {
  try {
    const options = parseArguments(process.argv.slice(2));
    startMcpProxy({
      cli: options.cli,
      childArgs: options.childArgs,
      poolOptions: {
        poolRunnerPath: options.poolRunnerPath,
        accountDirectory: options.accountDirectory,
        runtimeRoot: options.runtimeRoot,
      },
    });
  } catch (error) {
    process.stderr.write(`gpttoimage MCP proxy: ${error instanceof Error ? error.message : String(error)}\n`);
    process.exitCode = 1;
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === path.resolve(fileURLToPath(import.meta.url))) {
  main();
}
