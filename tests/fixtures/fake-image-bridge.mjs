import fs from 'node:fs';
import path from 'node:path';

function option(args, name, fallback) {
  const index = args.indexOf(name);
  return index >= 0 && index + 1 < args.length ? args[index + 1] : fallback;
}

function options(args, name) {
  const values = [];
  for (let index = 0; index < args.length; index += 1) {
    if (args[index] === name && index + 1 < args.length) values.push(args[index + 1]);
  }
  return values;
}

function readStdin() {
  return new Promise((resolve, reject) => {
    let value = '';
    process.stdin.setEncoding('utf8');
    process.stdin.on('data', (chunk) => { value += chunk; });
    process.stdin.on('end', () => resolve(value));
    process.stdin.on('error', reject);
  });
}

const args = process.argv.slice(2);
if (args[0] !== 'image' || args[1] !== '-') {
  process.stderr.write(JSON.stringify({ ok: false, error: 'expected image prompt on stdin' }) + '\n');
  process.exit(2);
}

const started = Date.now();
const prompt = await readStdin();
const out = option(args, '--out');
const size = option(args, '--size', '1024x1024');
const quality = option(args, '--quality', 'high');
const references = options(args, '--ref');
const authPath = process.env.CHATGPT_BRIDGE_AUTH_FILE;
if (!authPath || !fs.existsSync(authPath)) {
  process.stderr.write(JSON.stringify({ ok: false, error: 'runtime auth missing' }) + '\n');
  process.exit(3);
}

const auth = JSON.parse(fs.readFileSync(authPath, 'utf8'));
const mode = process.env.FAKE_BRIDGE_MODE || 'success';
const delay = Number.parseInt(process.env.FAKE_BRIDGE_DELAY_MS || '0', 10);
if (delay > 0) await new Promise((resolve) => setTimeout(resolve, delay));

if (mode === 'rotate-fail') {
  auth.tokens.refresh_token = 'fake-process-rotated-refresh';
  auth.last_refresh = new Date(Date.now() + 60_000).toISOString();
  fs.writeFileSync(authPath, JSON.stringify(auth, null, 2) + '\n', 'utf8');
}

const ended = Date.now();
if (process.env.FAKE_BRIDGE_CAPTURE) {
  fs.mkdirSync(path.dirname(process.env.FAKE_BRIDGE_CAPTURE), { recursive: true });
  fs.writeFileSync(process.env.FAKE_BRIDGE_CAPTURE, JSON.stringify({
    prompt,
    size,
    quality,
    references,
    auth_file_was_present: true,
    test_account_id: auth.tokens.account_id,
    working_directory: process.cwd(),
    started,
    ended,
  }, null, 2) + '\n', 'utf8');
}

if (mode === 'rotate-fail') {
  process.stderr.write(JSON.stringify({
    ok: false,
    error: 'forced failure fake-refresh-token fake-process-rotated-refresh',
  }) + '\n');
  process.exit(1);
}

if (mode === 'identity-fail') {
  process.stderr.write(JSON.stringify({
    ok: false,
    error: [
      auth.tokens.id_token,
      auth.tokens.access_token,
      auth.tokens.refresh_token,
      auth.tokens.account_id,
      authPath,
      process.env.FAKE_BRIDGE_EXTRA_SECRET || '',
    ].join(' '),
  }) + '\n');
  process.exit(1);
}

fs.mkdirSync(path.dirname(path.resolve(out)), { recursive: true });
fs.writeFileSync(out, Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]));
process.stdout.write(JSON.stringify({
  ok: true,
  file: path.resolve(out),
  bytes: 8,
  latency_ms: ended - started,
  revised_prompt: null,
}) + '\n');
