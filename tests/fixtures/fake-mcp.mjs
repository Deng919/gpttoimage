import readline from 'node:readline';

const argumentsSet = new Set(process.argv.slice(2));
const environmentMode = process.env.GPTTOIMAGE_FAKE_MCP_MODE ?? '';
if (argumentsSet.has('--exit-early')) {
  process.exit(9);
}

const tools = [
  { name: 'generate_image', description: 'Generate an image', inputSchema: { type: 'object' } },
  { name: 'chat', description: 'Chat', inputSchema: { type: 'object' } },
  { name: 'health', description: 'Health check', inputSchema: { type: 'object' } },
];

const lines = readline.createInterface({ input: process.stdin });
lines.on('line', (line) => {
  let message;
  try {
    message = JSON.parse(line);
  } catch {
    return;
  }

  if (argumentsSet.has('--hang')) {
    return;
  }

  if (message.method === 'initialize' && Object.hasOwn(message, 'id')) {
    process.stdout.write(`${JSON.stringify({
      jsonrpc: '2.0',
      id: message.id,
      result: {
        protocolVersion: '2024-11-05',
        capabilities: { tools: {} },
        serverInfo: { name: 'fake-gpttoimage-mcp', version: '1.0.0' },
      },
    })}\n`);
    return;
  }

  if (message.method === 'tools/list' && Object.hasOwn(message, 'id')) {
    const listedTools = argumentsSet.has('--missing-tool') || environmentMode === 'missing-tool'
      ? tools.filter((tool) => tool.name !== 'health')
      : tools;
    process.stdout.write(`${JSON.stringify({
      jsonrpc: '2.0',
      id: message.id,
      result: { tools: listedTools },
    })}\n`);
  }
});
