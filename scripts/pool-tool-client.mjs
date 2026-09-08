import { createRequire } from 'node:module';
import { pathToFileURL } from 'node:url';

const cli = process.argv[2];
const require = createRequire(cli);
const { Client } = await import(pathToFileURL(require.resolve('@modelcontextprotocol/sdk/client/index.js')).href);
const { StdioClientTransport } = await import(pathToFileURL(require.resolve('@modelcontextprotocol/sdk/client/stdio.js')).href);
let input = '';
for await (const chunk of process.stdin) input += chunk.toString('utf8');
const request = JSON.parse(input);
const client = new Client({ name: 'cockpit-account-pool', version: '1.0.0' }, { capabilities: {} });
const transport = new StdioClientTransport({
  command: process.execPath, args: [cli, 'mcp'],
  env: process.env, cwd: process.cwd(), stderr: 'pipe',
});
// Keep bridge diagnostics private: the public result is sanitized by the parent.
transport.stderr?.resume();
try {
  await client.connect(transport);
  const result = await client.callTool(request, undefined, { timeout: 240000 });
  if (request.name === 'health') {
    for (const block of result.content ?? []) {
      if (block.type !== 'text') continue;
      try {
        const status = JSON.parse(block.text);
        delete status.auth?.source_path;
        delete status.remedy;
        status.auth_source = 'codexID_account_pool';
        status.check_scope = 'credential_load_or_refresh; image generation not tested';
        if (status.ok === false) result.isError = true;
        block.text = JSON.stringify(status);
      } catch { /* preserve other text for parent sanitization */ }
    }
  }
  process.stdout.write(JSON.stringify(result));
} catch {
  process.stdout.write(JSON.stringify({ isError: true, content: [{ type: 'text', text: 'Selected account bridge request failed or timed out.' }] }));
} finally {
  await client.close();
}
