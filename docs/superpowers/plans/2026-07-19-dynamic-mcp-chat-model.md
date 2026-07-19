# Dynamic MCP Chat Model Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Insert a transparent MCP stdio proxy that dynamically selects a current Codex text model for `chatgpt_bridge.chat` only when the caller omits `model`, while preserving strict explicit models and all existing image, health, authentication, and Cockpit behavior.

**Architecture:** A repository-owned Node.js proxy launches the pinned `chatgpt-bridge@0.3.0` MCP child, remaps JSON-RPC request IDs, updates the `chat` schema, and injects/retries model candidates from the newest valid Codex model catalog. The PowerShell installer and verifier register and validate the proxy without patching upstream `node_modules`.

**Tech Stack:** Node.js 22+ ESM, built-in `node:test`, Windows PowerShell 5.1, JSON-RPC/MCP over stdio, Git.

---

## File Structure

- Create `scripts/chatgpt-bridge-mcp-proxy.mjs`: catalog selection, candidate filtering, MCP transport, strict explicit-model behavior, automatic unsupported-model retry, schema correction, and child lifecycle.
- Create `tests/mcp-proxy.test.mjs`: unit and process-level proxy tests.
- Create `tests/fixtures/fake-dynamic-mcp.mjs`: deterministic child MCP with chat/model/error/delay controls.
- Modify `package.json`: run proxy tests before existing PowerShell suites.
- Modify `scripts/GptToImage.psm1`: generate managed MCP blocks containing proxy and Bridge CLI paths.
- Modify `install.ps1`: copy proxy, configure it, and verify through it.
- Modify `verify.ps1`: verify proxy presence/configuration and run the MCP handshake through it.
- Modify `tests/run-tests.ps1`: installer, verifier, rollback, path, and managed-block assertions.
- Modify `install-cockpit-wrapper.ps1`: add dynamic-chat guidance to the managed Agent block.
- Modify `tests/run-cockpit-tests.ps1`: assert the Agent block's dynamic/strict chat rules.
- Modify `README.md`, `SECURITY.md`, `docs/API.md`, `docs/ARCHITECTURE.md`, `docs/TROUBLESHOOTING.md`, and `examples/prompts.md`: document the proxy and corrected chat contract.

### Task 1: Model catalog resolver

**Files:**

- Create: `scripts/chatgpt-bridge-mcp-proxy.mjs`
- Create: `tests/mcp-proxy.test.mjs`
- Modify: `package.json`

- [ ] **Step 1: Write failing resolver tests**

Create catalog helpers in the test and import the wished-for exports:

```js
import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import {
  loadDynamicModelCandidates,
  isUnsupportedModelResult,
  rewriteToolsList,
} from '../scripts/chatgpt-bridge-mcp-proxy.mjs';

function writeCatalog(root, name, models) {
  const file = path.join(root, name);
  writeFileSync(file, JSON.stringify({ models }), 'utf8');
  return file;
}

test('filters, deduplicates, and sorts eligible text models', () => {
  const root = mkdtempSync(path.join(os.tmpdir(), 'gpttoimage-models-'));
  const file = writeCatalog(root, 'current-model-catalog.json', [
    { slug: 'gpt-5.6-terra', visibility: 'list', supported_in_api: true, priority: 2, input_modalities: ['text'] },
    { slug: 'gpt-5.6-sol', visibility: 'list', supported_in_api: true, priority: 1, input_modalities: ['text', 'image'] },
    { slug: 'gpt-5.6-sol', visibility: 'list', supported_in_api: true, priority: 9 },
    { slug: 'gpt-image-2', visibility: 'list', supported_in_api: true, priority: 0, input_modalities: ['text'] },
    { slug: 'codex-auto-review', visibility: 'list', supported_in_api: true, priority: 0 },
    { slug: 'hidden-model', visibility: 'hide', supported_in_api: true, priority: 0 },
    { slug: 'non-api', visibility: 'list', supported_in_api: false, priority: 0 },
    { slug: 'audio-only', visibility: 'list', supported_in_api: true, priority: 0, input_modalities: ['audio'] },
  ]);
  assert.deepEqual(loadDynamicModelCandidates({ GPTTOIMAGE_MODEL_CATALOG: file }), ['gpt-5.6-sol', 'gpt-5.6-terra']);
});

test('override catalog is strict and malformed catalogs fail safely', () => {
  assert.throws(
    () => loadDynamicModelCandidates({ GPTTOIMAGE_MODEL_CATALOG: 'relative.json' }),
    /absolute/i,
  );
});
```

Required separately named resolver cases are: newest valid catalog selection under `CODEX_HOME`; non-numeric priorities sorting last; no candidates; invalid UTF-8; invalid JSON; missing directory; absent `input_modalities`; and exact-slug deduplication. Each case calls `loadDynamicModelCandidates` directly and asserts the exact returned slug array or the generic error text from the design.

- [ ] **Step 2: Run proxy tests and verify RED**

```powershell
node --test .\tests\mcp-proxy.test.mjs
```

Expected: failure because `scripts/chatgpt-bridge-mcp-proxy.mjs` does not exist.

- [ ] **Step 3: Implement the resolver and pure response helpers**

Export these exact functions:

```js
export function loadDynamicModelCandidates(env = process.env) {
  const override = env.GPTTOIMAGE_MODEL_CATALOG;
  const files = override
    ? resolveStrictOverride(override)
    : discoverCatalogFiles(env.CODEX_HOME || path.join(env.USERPROFILE || os.homedir(), '.codex'));
  const catalogs = files.flatMap(readValidCatalog);
  if (catalogs.length === 0) throw new Error('No valid Codex model catalog is available.');
  catalogs.sort((a, b) => b.mtimeMs - a.mtimeMs || compareOrdinal(a.path, b.path));
  const seen = new Set();
  const candidates = catalogs[0].models
    .filter(isEligibleTextModel)
    .sort(compareModelPriority)
    .map((entry) => entry.slug)
    .filter((slug) => !seen.has(slug) && seen.add(slug));
  if (candidates.length === 0) throw new Error('The current Codex model catalog contains no eligible chat models.');
  return candidates;
}

export function isUnsupportedModelResult(result, model) {
  if (result?.isError !== true) return false;
  const text = (result.content || []).filter((item) => item?.type === 'text').map((item) => item.text).join('\n');
  return text.includes(`The '${model}' model is not supported when using Codex with a ChatGPT account.`);
}

export function rewriteToolsList(result) {
  const clone = structuredClone(result);
  const chat = clone?.tools?.find((tool) => tool?.name === 'chat');
  const model = chat?.inputSchema?.properties?.model;
  if (model) model.description = 'Optional upstream model id. When omitted, gpttoimage dynamically selects a current eligible Codex text model. An explicitly supplied model is used exactly and is never replaced.';
  return clone;
}
```

Use strict UTF-8 decoding, safe generic errors without catalog paths, `visibility === 'list'`, `supported_in_api === true`, optional text modality validation, image/review exclusions, numeric ascending priority, and ordinal slug tie-breaking.

- [ ] **Step 4: Add the proxy test command and verify GREEN**

Update `package.json`:

```json
{
  "scripts": {
    "test": "node --test ./tests/mcp-proxy.test.mjs && powershell -NoProfile -ExecutionPolicy Bypass -File ./tests/run-tests.ps1 && powershell -NoProfile -ExecutionPolicy Bypass -File ./tests/run-cockpit-tests.ps1",
    "test:proxy": "node --test ./tests/mcp-proxy.test.mjs"
  }
}
```

Run:

```powershell
npm.cmd run test:proxy
```

Expected: resolver and helper tests pass.

- [ ] **Step 5: Commit resolver work**

```powershell
git add scripts/chatgpt-bridge-mcp-proxy.mjs tests/mcp-proxy.test.mjs package.json
git commit -m "feat: resolve dynamic MCP chat models"
```

### Task 2: Transparent MCP transport and retry

**Files:**

- Modify: `scripts/chatgpt-bridge-mcp-proxy.mjs`
- Modify: `tests/mcp-proxy.test.mjs`
- Create: `tests/fixtures/fake-dynamic-mcp.mjs`

- [ ] **Step 1: Write failing process-level tests**

Create a fake MCP child that handles `initialize`, `tools/list`, and `tools/call`:

```js
if (message.method === 'tools/call') {
  const { name, arguments: args = {} } = message.params;
  if (name === 'chat') {
    if (String(args.model).startsWith('unsupported-')) {
      reply(message.id, {
        isError: true,
        content: [{ type: 'text', text: `The '${args.model}' model is not supported when using Codex with a ChatGPT account.` }],
      });
    } else if (args.model === 'auth-error') {
      reply(message.id, { isError: true, content: [{ type: 'text', text: 'AUTH_MISSING' }] });
    } else {
      reply(message.id, { content: [{ type: 'text', text: JSON.stringify({ model: args.model, args }) }] });
    }
    return;
  }
  reply(message.id, { content: [{ type: 'text', text: `${name}-ok` }] });
}
```

In `tests/mcp-proxy.test.mjs`, spawn the proxy with `--cli <fake>` and a temporary override catalog. Add assertions for:

```js
test('automatic chat retries only unsupported candidates', async () => {
  const client = await startProxy({ models: ['unsupported-first', 'working-second'] });
  const result = await client.call('tools/call', { name: 'chat', arguments: { prompt: 'hello', system: 'brief', attachments: ['note.md'], future: 7 } });
  const payload = JSON.parse(result.content[0].text);
  assert.equal(payload.model, 'working-second');
  assert.deepEqual(payload.args, { prompt: 'hello', system: 'brief', attachments: ['note.md'], future: 7, model: 'working-second' });
});

test('explicit model is strict and never retried', async () => {
  const client = await startProxy({ models: ['working-auto'] });
  const result = await client.call('tools/call', { name: 'chat', arguments: { prompt: 'hello', model: 'unsupported-explicit' } });
  assert.equal(result.isError, true);
  assert.match(result.content[0].text, /unsupported-explicit/);
  assert.equal(await client.chatCallCount(), 1);
});
```

Required separately named process cases are: automatic first-candidate success; generic/auth errors stopping without retry; all candidates unsupported; catalog replacement between two calls; missing catalog preventing child chat; `health` pass-through; `generate_image` pass-through; rewritten tool schema; concurrent out-of-order responses with numeric and string IDs; notifications; child exit; stderr not entering stdout; paths with spaces/non-ASCII; and stdin shutdown. Each case uses the same `startProxy` JSON-RPC harness, asserts the exact response ID/result, and checks the fake child's captured call count and arguments.

- [ ] **Step 2: Run proxy tests and verify RED**

```powershell
npm.cmd run test:proxy
```

Expected: process tests fail because the script only exports pure helpers and does not proxy MCP.

- [ ] **Step 3: Implement the proxy transport**

Implement `main()` and transport state with these invariants:

```js
const pending = new Map();
let nextChildId = 1;

function forwardClientRequest(message) {
  const childId = `gpttoimage-${nextChildId++}`;
  const context = { originalId: message.id, method: message.method, request: structuredClone(message) };
  if (message.method === 'tools/call' && message.params?.name === 'chat' && !Object.hasOwn(message.params.arguments || {}, 'model')) {
    context.candidates = loadDynamicModelCandidates(process.env);
    context.candidateIndex = 0;
    message = withModel(message, context.candidates[0]);
  }
  pending.set(childId, context);
  child.stdin.write(`${JSON.stringify({ ...message, id: childId })}\n`);
}

function handleChildResponse(message) {
  const context = pending.get(message.id);
  if (!context) return writeClient(message);
  pending.delete(message.id);
  if (context.candidates && isUnsupportedModelResult(message.result, context.candidates[context.candidateIndex])) {
    context.candidateIndex += 1;
    if (context.candidateIndex < context.candidates.length) return retryContext(context);
    message.result = dynamicModelsExhaustedResult(context.candidates.length);
  }
  if (context.method === 'tools/list' && message.result) message.result = rewriteToolsList(message.result);
  writeClient({ ...message, id: context.originalId });
}
```

Parse `--cli <absolute file>` and `--cli=<absolute file>`, spawn `process.execPath` with `[cli, 'mcp']`, preserve cwd/environment, remap every client request ID, forward notifications, bound child stderr to 8192 bytes, generate generic pending-request errors on child exit, and terminate child on proxy shutdown/signals. Return an MCP tool-level safe error when automatic catalog resolution fails.

- [ ] **Step 4: Run proxy tests and full regression suite**

```powershell
npm.cmd run test:proxy
npm.cmd test
```

Expected: proxy tests and the existing MCP/Cockpit suites pass with zero failures.

- [ ] **Step 5: Commit transport work**

```powershell
git add scripts/chatgpt-bridge-mcp-proxy.mjs tests/mcp-proxy.test.mjs tests/fixtures/fake-dynamic-mcp.mjs
git commit -m "feat: proxy dynamic MCP chat requests"
```

### Task 3: Installer and verifier integration

**Files:**

- Modify: `scripts/GptToImage.psm1`
- Modify: `install.ps1`
- Modify: `verify.ps1`
- Modify: `tests/run-tests.ps1`

- [ ] **Step 1: Write failing managed-block and lifecycle tests**

Update managed-block tests to call:

```powershell
$block = New-GptToImageManagedBlock `
    -NodePath 'C:\Program Files\nodejs\node.exe' `
    -ProxyPath 'D:\AI 项目\gpttoimage-mcp-proxy.mjs' `
    -CliPath 'D:\AI 项目\node_modules\chatgpt-bridge\dist\cli.js'

Assert-True ($block.Contains('args = ["D:\\AI 项目\\gpttoimage-mcp-proxy.mjs", "--cli", "D:\\AI 项目\\node_modules\\chatgpt-bridge\\dist\\cli.js"]')) 'managed block must launch proxy with Bridge CLI'
```

Extend installer tests so successful installation contains the proxy, config points to it, verifier launches it, WhatIf creates nothing, and verification failure restores the original config. Extend verifier tests so missing proxy and mismatched proxy path fail read-only. In the existing uninstall fixture, create an installed `gpttoimage-mcp-proxy.mjs`; assert ordinary uninstall preserves it with the install directory and `-RemoveFiles` removes it as part of that verified directory.

- [ ] **Step 2: Run PowerShell tests and verify RED**

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

Expected: failures because managed block, installer, and verifier do not accept a proxy path.

- [ ] **Step 3: Implement managed-block and installation changes**

Change the function signature and emitted block:

```powershell
function New-GptToImageManagedBlock {
    param(
        [Parameter(Mandatory)][string]$NodePath,
        [Parameter(Mandatory)][string]$ProxyPath,
        [Parameter(Mandatory)][string]$CliPath
    )
    $node = ConvertTo-GptToImageTomlString -Value $NodePath
    $proxy = ConvertTo-GptToImageTomlString -Value $ProxyPath
    $cli = ConvertTo-GptToImageTomlString -Value $CliPath
    return @(
        $script:GptToImageBeginMarker
        '[mcp_servers.chatgpt_bridge]'
        "command = `"$node`""
        "args = [`"$proxy`", `"--cli`", `"$cli`"]"
        'startup_timeout_sec = 30'
        'tool_timeout_sec = 300'
        $script:GptToImageEndMarker
    ) -join "`n"
}
```

In `install.ps1`, define source/installed proxy paths, require source before mutation, copy after npm install, generate the block with all three paths, and invoke the verifier as:

```powershell
Invoke-GptToImageProcess -FilePath $resolvedNode -ArgumentList @(
    $verifierPath, '--node', $resolvedNode, '--cli', $installedProxyPath,
    '--timeout', '30000', "--server-arg=--cli=$bridgeCliPath"
) -WorkingDirectory $installPath | Out-Host
```

Make `verify.ps1` require the installed proxy, generate the same expected block, and handshake through the proxy while leaving doctor pointed at the Bridge CLI.

- [ ] **Step 4: Run lifecycle and full tests**

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
npm.cmd test
```

Expected: installer/verifier tests and all regressions pass.

- [ ] **Step 5: Commit integration work**

```powershell
git add scripts/GptToImage.psm1 install.ps1 verify.ps1 tests/run-tests.ps1
git commit -m "feat: install the dynamic MCP chat proxy"
```

### Task 4: Agent guidance and documentation

**Files:**

- Modify: `install-cockpit-wrapper.ps1`
- Modify: `tests/run-cockpit-tests.ps1`
- Modify: `README.md`
- Modify: `SECURITY.md`
- Modify: `docs/API.md`
- Modify: `docs/ARCHITECTURE.md`
- Modify: `docs/TROUBLESHOOTING.md`
- Modify: `examples/prompts.md`

- [ ] **Step 1: Write failing Agent-block assertions**

```powershell
Assert-True $firstContent.Contains('omit `model`') 'Agent block must allow dynamic chat selection'
Assert-True $firstContent.Contains('explicitly supplies `model`') 'Agent block must preserve explicit chat models'
Assert-True $firstContent.Contains('must not add its own model fallback loop') 'Agent block must prevent duplicate retries'
```

- [ ] **Step 2: Run Cockpit tests and verify RED**

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-cockpit-tests.ps1
```

Expected: new Agent guidance assertions fail.

- [ ] **Step 3: Update Agent block and public docs**

Add these rules to `New-CockpitAgentBlock`:

```text
- For `chatgpt_bridge.chat`, normally omit `model`; the installed MCP proxy dynamically selects a current eligible Codex text model.
- If the user explicitly supplies `model`, pass it exactly. The proxy will not replace it, and the agent must not add its own model fallback loop.
```

Document proxy architecture, catalog selection, strict explicit models, narrow unsupported-only retries, safe catalog errors, pass-through image/health behavior, restart requirements, and troubleshooting commands. Replace every example that advertises `gpt-5.2` as the default.

- [ ] **Step 4: Run documentation and full checks**

```powershell
rg -n "gpt-5\.2|dynamic|explicit" README.md SECURITY.md docs examples install-cockpit-wrapper.ps1
npm.cmd test
git diff --check
```

Expected: no user-facing stale `gpt-5.2` default; all tests pass; no whitespace errors.

- [ ] **Step 5: Commit documentation**

```powershell
git add install-cockpit-wrapper.ps1 tests/run-cockpit-tests.ps1 README.md SECURITY.md docs/API.md docs/ARCHITECTURE.md docs/TROUBLESHOOTING.md examples/prompts.md
git commit -m "docs: explain dynamic MCP chat models"
```

### Task 5: Final verification, deployment, and push

**Files:**

- Deploy: `%LOCALAPPDATA%\gpttoimage\chatgpt-bridge\gpttoimage-mcp-proxy.mjs`
- Update with backup: `%USERPROFILE%\.codex\config.toml`
- Update with backup: `%USERPROFILE%\.codex\AGENTS.md`

- [ ] **Step 1: Run final repository verification**

```powershell
npm.cmd test
git diff --check
git status --short --branch
```

Expected: proxy tests plus MCP and Cockpit suites pass; worktree is clean after commits.

- [ ] **Step 2: Install and verify the managed MCP**

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-cockpit-wrapper.ps1
```

Expected: proxy and Bridge are installed, config and Agent backups are created when content changes, doctor is healthy, and MCP tools list contains `chat`, `generate_image`, and `health`.

- [ ] **Step 3: Run installed live logic checks**

Use a standalone JSON-RPC harness against the installed proxy:

```text
1. tools/list: chat schema says dynamic omitted model and strict explicit model.
2. health: ok=true.
3. chat without model: returns OK.
4. chat with model="unsupported-explicit-test": returns the upstream unsupported error and performs one child chat call only.
5. generate_image: verify schema/pass-through wiring only; do not generate an image.
```

Never print authentication data or model-catalog file contents.

- [ ] **Step 4: Merge, retest, push, and clean up**

```powershell
git checkout main
git pull --ff-only
git merge --ff-only feature/dynamic-mcp-chat-model
npm.cmd test
git push origin main
```

After the push succeeds, remove the owned `.worktrees/dynamic-mcp-chat-model` worktree, prune registrations, and delete the merged local feature branch. Report the final commit, test counts, installed paths, live chat results, and the requirement to restart Codex before app-managed MCP processes use the new proxy.
