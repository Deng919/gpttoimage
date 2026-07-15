import { spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import readline from 'node:readline';

const REQUIRED_TOOLS = ['chat', 'generate_image', 'health'];

function parseArguments(argv) {
  const options = { node: '', cli: '', timeout: 30000, serverArgs: [] };
  for (let index = 0; index < argv.length; index += 1) {
    const argument = argv[index];
    if (argument === '--node') {
      options.node = argv[index + 1] ?? '';
      index += 1;
    } else if (argument === '--cli') {
      options.cli = argv[index + 1] ?? '';
      index += 1;
    } else if (argument === '--timeout') {
      options.timeout = Number(argv[index + 1]);
      index += 1;
    } else if (argument.startsWith('--server-arg=')) {
      options.serverArgs.push(argument.slice('--server-arg='.length));
    } else {
      throw new Error(`Unknown argument: ${argument}`);
    }
  }

  if (!options.node) throw new Error('Missing required --node argument.');
  if (!options.cli) throw new Error('Missing required --cli argument.');
  if (!Number.isInteger(options.timeout) || options.timeout < 1) {
    throw new Error('--timeout must be a positive integer in milliseconds.');
  }
  if (!existsSync(options.cli)) throw new Error(`MCP CLI not found: ${options.cli}`);
  return options;
}

async function verifyMcp(options) {
  const child = spawn(options.node, [options.cli, ...options.serverArgs], {
    windowsHide: true,
    shell: false,
    stdio: ['pipe', 'pipe', 'pipe'],
  });
  const pending = new Map();
  let nextId = 1;
  let exited = false;
  let stderr = '';

  const rejectPending = (error) => {
    for (const { reject, timer } of pending.values()) {
      clearTimeout(timer);
      reject(error);
    }
    pending.clear();
  };

  child.stderr.setEncoding('utf8');
  child.stderr.on('data', (chunk) => {
    stderr = `${stderr}${chunk}`.slice(-8192);
  });

  const lines = readline.createInterface({ input: child.stdout });
  lines.on('line', (line) => {
    let message;
    try {
      message = JSON.parse(line);
    } catch {
      return;
    }

    if (!Object.hasOwn(message, 'id') || !pending.has(message.id)) return;
    const request = pending.get(message.id);
    pending.delete(message.id);
    clearTimeout(request.timer);
    if (message.error) {
      request.reject(new Error(`MCP ${request.method} error: ${JSON.stringify(message.error)}`));
    } else {
      request.resolve(message.result);
    }
  });

  child.on('error', (error) => {
    rejectPending(new Error(`Unable to start MCP process: ${error.message}`));
  });
  child.on('exit', (code, signal) => {
    exited = true;
    const detail = signal ? `signal ${signal}` : `exit code ${code}`;
    const suffix = stderr.trim() ? `; stderr: ${stderr.trim()}` : '';
    rejectPending(new Error(`MCP process exited before verification completed (${detail})${suffix}`));
  });

  const call = (method, params) => new Promise((resolve, reject) => {
    const id = nextId;
    nextId += 1;
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error(`MCP ${method} timed out after ${options.timeout} ms.`));
    }, options.timeout);
    pending.set(id, { method, resolve, reject, timer });
    child.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', id, method, params })}\n`, (error) => {
      if (!error || !pending.has(id)) return;
      pending.delete(id);
      clearTimeout(timer);
      reject(new Error(`Unable to write MCP ${method} request: ${error.message}`));
    });
  });

  try {
    await call('initialize', {
      protocolVersion: '2024-11-05',
      capabilities: {},
      clientInfo: { name: 'gpttoimage-verifier', version: '1.0.0' },
    });
    child.stdin.write(`${JSON.stringify({
      jsonrpc: '2.0',
      method: 'notifications/initialized',
      params: {},
    })}\n`);
    const result = await call('tools/list', {});
    if (!result || !Array.isArray(result.tools)) {
      throw new Error('MCP tools/list returned no tools array.');
    }

    const toolNames = [...new Set(result.tools.map((tool) => tool?.name).filter(Boolean))].sort();
    const missing = REQUIRED_TOOLS.filter((name) => !toolNames.includes(name));
    if (missing.length > 0) {
      throw new Error(`MCP server is missing required tools: ${missing.join(', ')}`);
    }
    return { ok: true, tools: toolNames };
  } finally {
    lines.close();
    child.stdin.end();
    if (!exited) child.kill();
  }
}

try {
  const options = parseArguments(process.argv.slice(2));
  const result = await verifyMcp(options);
  process.stdout.write(`${JSON.stringify(result)}\n`);
} catch (error) {
  process.stderr.write(`verify-mcp: ${error instanceof Error ? error.message : String(error)}\n`);
  process.exitCode = 1;
}
