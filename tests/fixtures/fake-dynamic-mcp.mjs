import { appendFileSync } from 'node:fs';
import readline from 'node:readline';

const flags = new Set(process.argv.slice(2));
const capturePath = process.env.GPTTOIMAGE_FAKE_CAPTURE || '';

function capture(value) {
  if (capturePath) appendFileSync(capturePath, `${JSON.stringify(value)}\n`, 'utf8');
}

function reply(id, result, delay = 0) {
  setTimeout(() => {
    process.stdout.write(`${JSON.stringify({ jsonrpc: '2.0', id, result })}\n`);
  }, delay);
}

if (flags.has('--stderr')) process.stderr.write('fake child diagnostic\n');
if (flags.has('--unicode-stderr')) process.stderr.write('界'.repeat(5000));

const tools = [
  {
    name: 'chat',
    description: 'Fake chat',
    inputSchema: {
      type: 'object',
      properties: {
        prompt: { type: 'string' },
        model: { type: 'string', description: 'Defaults to gpt-5.2.' },
      },
      required: ['prompt'],
    },
  },
  { name: 'generate_image', description: 'Fake image', inputSchema: { type: 'object' } },
  { name: 'health', description: 'Fake health', inputSchema: { type: 'object' } },
];

const lines = readline.createInterface({ input: process.stdin });
lines.on('line', (line) => {
  let message;
  try {
    message = JSON.parse(line);
  } catch {
    return;
  }

  if (!Object.hasOwn(message, 'id')) {
    capture({ kind: 'notification', method: message.method, params: message.params });
    return;
  }

  if (message.method === 'initialize') {
    reply(message.id, {
      protocolVersion: '2024-11-05',
      capabilities: { tools: {} },
      serverInfo: { name: 'fake-dynamic-mcp', version: '1.0.0' },
    });
    return;
  }
  if (message.method === 'tools/list') {
    if (flags.has('--exit-on-list')) process.exit(7);
    reply(message.id, { tools });
    return;
  }
  if (message.method !== 'tools/call') {
    reply(message.id, { echoed_method: message.method, echoed_params: message.params });
    return;
  }

  const name = message.params?.name;
  const args = message.params?.arguments || {};
  capture({ kind: 'tool', name, args });
  if (flags.has('--exit-on-call')) process.exit(7);

  if (name === 'chat') {
    const model = String(args.model ?? '');
    const delay = String(args.prompt).includes('slow') ? 150 : 0;
    if (model.startsWith('unsupported-')) {
      reply(message.id, {
        isError: true,
        content: [{
          type: 'text',
          text: `The '${model}' model is not supported when using Codex with a ChatGPT account.`,
        }],
      }, delay);
      return;
    }
    if (model === 'auth-error' || model === 'generic-error') {
      reply(message.id, {
        isError: true,
        content: [{ type: 'text', text: model === 'auth-error' ? 'AUTH_MISSING' : 'ordinary upstream failure' }],
      }, delay);
      return;
    }
    reply(message.id, {
      content: [{ type: 'text', text: JSON.stringify({ model, args }) }],
    }, delay);
    return;
  }

  reply(message.id, {
    content: [{ type: 'text', text: JSON.stringify({ name, args }) }],
  });
});
