import {
  existsSync,
  readFileSync,
  readdirSync,
  statSync,
} from 'node:fs';
import { spawn } from 'node:child_process';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';

const MODEL_DESCRIPTION = 'Optional upstream model id. When omitted, gpttoimage dynamically selects a current eligible Codex text model. An explicitly supplied model is used exactly and is never replaced.';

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
      mtimeMs: statSync(pathname).mtimeMs,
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
    if (!catalog) throw new Error('No valid Codex model catalog is available.');
    return [catalog];
  }

  const codexHome = env.CODEX_HOME
    || path.join(env.USERPROFILE || os.homedir(), '.codex');
  let entries;
  try {
    entries = readdirSync(codexHome, { withFileTypes: true });
  } catch {
    return [];
  }
  return entries
    .filter((entry) => entry.isFile() && entry.name.endsWith('-model-catalog.json'))
    .map((entry) => readCatalog(path.join(codexHome, entry.name)))
    .filter(Boolean);
}

function isEligibleTextModel(entry) {
  if (!entry || typeof entry !== 'object') return false;
  if (typeof entry.slug !== 'string' || entry.slug.trim() === '') return false;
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
    throw new Error('No valid Codex model catalog is available.');
  }
  catalogs.sort((left, right) => right.mtimeMs - left.mtimeMs || compareOrdinal(left.path, right.path));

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
  return clone;
}

function parseArguments(argv) {
  let cli = '';
  const childArgs = [];
  for (let index = 0; index < argv.length; index += 1) {
    const argument = argv[index];
    if (argument === '--cli') {
      cli = argv[index + 1] || '';
      index += 1;
    } else if (argument.startsWith('--cli=')) {
      cli = argument.slice('--cli='.length);
    } else if (argument.startsWith('--child-arg=')) {
      childArgs.push(argument.slice('--child-arg='.length));
    } else {
      throw new Error(`Unknown proxy argument: ${argument}`);
    }
  }
  if (!cli) throw new Error('Missing required --cli argument.');
  if (!path.isAbsolute(cli)) throw new Error('Bridge CLI path must be absolute.');
  if (!existsSync(cli)) throw new Error('Bridge CLI was not found.');
  return { cli, childArgs };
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
    });
  } catch (error) {
    process.stderr.write(`gpttoimage MCP proxy: ${error instanceof Error ? error.message : String(error)}\n`);
    process.exitCode = 1;
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === path.resolve(fileURLToPath(import.meta.url))) {
  main();
}
