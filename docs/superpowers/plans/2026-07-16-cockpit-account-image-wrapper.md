# Cockpit Account Image Wrapper Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add and deploy a PowerShell image wrapper that re-reads one Cockpit account export on every call and safely supplies it to `chatgpt-bridge` without restarting Codex.

**Architecture:** Put all parsing, validation, temporary-auth, refresh write-back, process, and mutex logic in a focused module. Keep the installed entry script thin and copy both files with a dedicated installer that also maintains a marked block in the global Agent instructions. Tests invoke the real PowerShell module with synthetic JWTs and a fake Node-compatible bridge; no real credentials enter the repository or test output.

**Tech Stack:** Windows PowerShell 5.1, .NET file/JWT/ACL APIs, Node.js process invocation, repository-native PowerShell test harness, Git.

---

## File map

- Create `scripts/CockpitImage.psm1`: reusable implementation and dependency-injected invocation API.
- Create `scripts/Invoke-CockpitImage.ps1`: public wrapper with machine defaults and documented parameters.
- Create `install-cockpit-wrapper.ps1`: copies the wrapper to `D:\CodexTools\gpttoimage-session` and updates a marked global Agent block after a timestamped backup.
- Create `tests/run-cockpit-tests.ps1`: synthetic unit and integration tests.
- Create `tests/fixtures/fake-image-bridge.mjs`: fake bridge that validates the temporary auth path, simulates rotation/failure/delay, and never logs credentials.
- Modify `package.json`: add the Cockpit test command and include it in the main test command.
- Modify `README.md`: document install, account switching, and safe operation.
- Modify `docs/API.md`: document the PowerShell interface and routing behavior.
- Modify `.gitignore`: exclude runtime auth and generated live-test images.

### Task 1: Lock the Cockpit input contract

**Files:**
- Create: `tests/run-cockpit-tests.ps1`
- Create: `scripts/CockpitImage.psm1`

- [ ] **Step 1: Write failing parser tests**

Add a small test harness and synthetic JWT builder. Tests must cover one valid array entry, malformed JSON, zero/multiple entries, missing/empty fields, malformed JWTs, and access-token account mismatch. Construct JWTs with fake payloads only:

```powershell
function New-FakeJwt {
    param([hashtable]$Claims)
    $header = ConvertTo-Base64Url '{"alg":"none","typ":"JWT"}'
    $payload = ConvertTo-Base64Url ($Claims | ConvertTo-Json -Depth 8 -Compress)
    return "$header.$payload.fake-signature"
}

$account = 'acct_test_only'
$fixture = @([ordered]@{
    id_token = New-FakeJwt @{ exp = 1; 'https://api.openai.com/auth' = @{ chatgpt_account_id = $account } }
    access_token = New-FakeJwt @{ exp = [DateTimeOffset]::UtcNow.AddHours(1).ToUnixTimeSeconds(); 'https://api.openai.com/auth' = @{ chatgpt_account_id = $account } }
    refresh_token = 'fake-refresh-token'
    account_id = $account
    last_refresh = [DateTime]::UtcNow.ToString('o')
    email = 'fake@example.invalid'
    type = 'chatgpt'
    expired = $false
})
```

- [ ] **Step 2: Run the parser tests and verify RED**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-cockpit-tests.ps1`

Expected: FAIL because `scripts/CockpitImage.psm1` or `Read-CockpitAccount` does not exist.

- [ ] **Step 3: Implement the minimal parser and validator**

Implement and export these stable functions:

```powershell
Read-CockpitAccount -Path <absolute path>
ConvertFrom-CockpitJwt -Token <string> -FieldName <safe label>
Get-CockpitJwtAccountId -Payload <object>
Assert-CockpitAccount -Account <object>
```

`Read-CockpitAccount` returns an object containing `RawBytes`, `RawHash`, `Document`, `Account`, `AccessExpiryUtc`, and no printable credential representation. Errors mention field names only.

- [ ] **Step 4: Run parser tests and verify GREEN**

Run the same test command. Expected: all parser tests PASS, no token text in output.

- [ ] **Step 5: Commit parser behavior**

Run:

```powershell
git add scripts/CockpitImage.psm1 tests/run-cockpit-tests.ps1
git commit -m "feat: validate Cockpit account exports"
```

### Task 2: Create and clean restricted runtime auth

**Files:**
- Modify: `scripts/CockpitImage.psm1`
- Modify: `tests/run-cockpit-tests.ps1`

- [ ] **Step 1: Write failing runtime-auth tests**

Test the exact bridge shape, current-user-only ACL, unique filename, stale `auth-*.json` cleanup, and unconditional cleanup after a throwing callback. Assert credential fields in memory but never write their values to test output.

- [ ] **Step 2: Run tests and verify RED**

Expected: FAIL because `New-CockpitBridgeAuthFile` and `Remove-CockpitRuntimeAuthFiles` are missing.

- [ ] **Step 3: Implement restricted temporary auth**

Implement:

```powershell
New-CockpitBridgeAuthFile -Account <object> -RuntimeDirectory <absolute path>
Remove-CockpitRuntimeAuthFiles -RuntimeDirectory <absolute path> [-Except <path>]
Remove-CockpitBridgeAuthFile -Path <absolute path>
```

Write UTF-8 without BOM, set a protected ACL granting FullControl only to the current Windows identity, and create names as `auth-<GUID>.json`.

- [ ] **Step 4: Run tests and verify GREEN**

Expected: runtime-auth tests PASS and the temp test directories contain no auth files after each case.

- [ ] **Step 5: Commit runtime-auth behavior**

```powershell
git add scripts/CockpitImage.psm1 tests/run-cockpit-tests.ps1
git commit -m "feat: isolate temporary bridge authentication"
```

### Task 3: Add atomic refresh write-back

**Files:**
- Modify: `scripts/CockpitImage.psm1`
- Modify: `tests/run-cockpit-tests.ps1`

- [ ] **Step 1: Write failing rotation tests**

Cover unchanged tokens, rotated tokens, preservation of `email`, `type`, `expired`, and unknown metadata, exact one-element array shape, UTF-8 output, and source replacement during generation. The replacement test must prove that a newly written account file is not overwritten.

- [ ] **Step 2: Run tests and verify RED**

Expected: FAIL because `Update-CockpitAccountFromBridgeAuth` is missing.

- [ ] **Step 3: Implement compare-before-write atomic update**

Implement:

```powershell
Update-CockpitAccountFromBridgeAuth `
  -CockpitPath <path> `
  -OriginalHash <sha256> `
  -OriginalDocument <array> `
  -BridgeAuthPath <path>
```

Validate the refreshed bridge object before copying only the five token/refresh fields. Re-read and hash the Cockpit source immediately before replacement. Write a same-directory GUID temp file and call `[IO.File]::Replace($temp, $CockpitPath, $null, $true)`; always delete the temp on failure. Return `Updated`, `Unchanged`, or `SkippedSourceChanged` without identifiers.

- [ ] **Step 4: Run tests and verify GREEN**

Expected: rotation tests PASS and metadata remains byte-equivalent after JSON round-trip at the property-value level.

- [ ] **Step 5: Commit refresh persistence**

```powershell
git add scripts/CockpitImage.psm1 tests/run-cockpit-tests.ps1
git commit -m "feat: persist rotated Cockpit tokens atomically"
```

### Task 4: Invoke the bridge safely and serialize calls

**Files:**
- Create: `tests/fixtures/fake-image-bridge.mjs`
- Modify: `scripts/CockpitImage.psm1`
- Modify: `tests/run-cockpit-tests.ps1`

- [ ] **Step 1: Write failing process tests**

Test prompt via stdin, absolute PNG output, allowed size/quality, 0-8 references, `CHATGPT_BRIDGE_AUTH_FILE` only in the child, no fallback auth, successful output parsing, nonzero exit handling, credential redaction, token rotation on success and failure, and two-process mutex serialization.

- [ ] **Step 2: Run tests and verify RED**

Expected: FAIL because `Invoke-CockpitImage` and the fake bridge do not exist.

- [ ] **Step 3: Implement fake bridge fixture**

The Node fixture reads configuration from non-secret `FAKE_BRIDGE_MODE`, accepts the same `image - --out --size --quality --ref` shape, reads the prompt from stdin, checks the environment auth path, optionally rewrites synthetic auth values, optionally waits, writes a minimal PNG fixture, and returns JSON. It must never print auth contents.

- [ ] **Step 4: Implement safe child-process invocation**

Implement and export:

```powershell
Invoke-CockpitImage `
  -Prompt <string> -Out <absolute png> `
  [-Size <enum>] [-Quality <enum>] [-Reference <string[]>] [-DryRun] `
  -CockpitPath <path> -RuntimeDirectory <path> -NodePath <path> -BridgeCliPath <path>
```

Use a `Local\gpttoimage-cockpit-<SHA256(path)>` mutex. Use `System.Diagnostics.ProcessStartInfo` so only the child receives `CHATGPT_BRIDGE_AUTH_FILE`, send the prompt through standard input, capture output, redact all credential strings before errors, inspect/write back auth after every bridge exit, and delete temp auth in `finally`.

- [ ] **Step 5: Run tests and verify GREEN**

Expected: all process and concurrency tests PASS, no credential fixture appears in console output, and no runtime auth remains.

- [ ] **Step 6: Commit invocation behavior**

```powershell
git add scripts/CockpitImage.psm1 tests/run-cockpit-tests.ps1 tests/fixtures/fake-image-bridge.mjs
git commit -m "feat: generate images with the current Cockpit account"
```

### Task 5: Add the public wrapper and installer

**Files:**
- Create: `scripts/Invoke-CockpitImage.ps1`
- Create: `install-cockpit-wrapper.ps1`
- Modify: `tests/run-cockpit-tests.ps1`

- [ ] **Step 1: Write failing entry and installer tests**

Test parameter forwarding, machine defaults, marked Agent block insertion/replacement, timestamped Agent backup, idempotent copy, and dry-run installation into a test directory.

- [ ] **Step 2: Run tests and verify RED**

Expected: FAIL because the entry and installer do not exist.

- [ ] **Step 3: Implement the thin entry script**

Defaults:

```powershell
CockpitPath     = 'D:\CodexTools\codexID\codexID.txt'
RuntimeDirectory = "$env:LOCALAPPDATA\gpttoimage\session-runtime"
NodePath        = 'C:\Users\xun\AppData\Local\Programs\nodejs\node.exe'
BridgeCliPath   = 'D:\Desktop\AI相关\chatgpt-bridge\node_modules\chatgpt-bridge\dist\cli.js'
```

The installed filename is `generate-current-account.ps1`. It imports `CockpitImage.psm1`, invokes `Invoke-CockpitImage`, and emits one compact JSON result.

- [ ] **Step 4: Implement the installer and Agent marked block**

Copy the script/module to `D:\CodexTools\gpttoimage-session`. Before changing `%USERPROFILE%\.codex\AGENTS.md`, create `AGENTS.md.gpttoimage-<timestamp>.bak`. Manage only:

```text
<!-- >>> gpttoimage cockpit wrapper >>>
...
<!-- <<< gpttoimage cockpit wrapper <<< -->
```

The block instructs Codex to use the wrapper for local-subscription/web-backed generation, always pass an absolute `-Out`, and never reveal credentials or silently fall back to another account.

- [ ] **Step 5: Run tests and verify GREEN**

Expected: all entry and installer tests PASS and repeated installation produces one managed block.

- [ ] **Step 6: Commit install support**

```powershell
git add scripts/Invoke-CockpitImage.ps1 install-cockpit-wrapper.ps1 tests/run-cockpit-tests.ps1
git commit -m "feat: install the Cockpit image wrapper"
```

### Task 6: Document and integrate the test suite

**Files:**
- Modify: `package.json`
- Modify: `README.md`
- Modify: `docs/API.md`
- Modify: `.gitignore`

- [ ] **Step 1: Add package test routing**

Set `test` to run both `tests/run-tests.ps1` and `tests/run-cockpit-tests.ps1` sequentially, and add `test:cockpit` for the new suite.

- [ ] **Step 2: Document exact commands and switching semantics**

Document installation, `-Prompt`, `-Out`, `-Size`, `-Quality`, `-Reference`, `-DryRun`, the one-account Cockpit format without sample secrets, next-call account switching, refresh write-back, and recovery guidance.

- [ ] **Step 3: Ignore sensitive/runtime artifacts**

Add patterns for `codexID.txt`, `session-runtime/`, and `gpttoimage-tests/` while retaining source fixtures.

- [ ] **Step 4: Run full tests**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -Command "& .\tests\run-tests.ps1; if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }; & .\tests\run-cockpit-tests.ps1"`

Expected: original 26 tests and all Cockpit tests PASS.

- [ ] **Step 5: Commit documentation and integration**

```powershell
git add package.json README.md docs/API.md .gitignore
git commit -m "docs: explain Cockpit account image generation"
```

### Task 7: Deploy and verify on this machine

**Files:**
- Install: `D:\CodexTools\gpttoimage-session\generate-current-account.ps1`
- Install: `D:\CodexTools\gpttoimage-session\CockpitImage.psm1`
- Modify with backup: `C:\Users\xun\.codex\AGENTS.md`

- [ ] **Step 1: Run installer dry-run**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File .\install-cockpit-wrapper.ps1 -WhatIf`

Expected: planned paths only; no file changes.

- [ ] **Step 2: Run installer**

Run: `powershell -NoProfile -ExecutionPolicy Bypass -File .\install-cockpit-wrapper.ps1`

Expected: exact installed paths plus Agent backup path; no credential values.

- [ ] **Step 3: Validate the real Cockpit file without upstream access**

Run installed wrapper with `-DryRun` and an absolute test output. Expected: valid one-account status and expiry metadata only.

- [ ] **Step 4: Generate one low-quality live image**

Create `D:\Downloads\gpttoimage-tests\2026-07-16` and generate a simple 1024x1024 low-quality test PNG using the installed wrapper. Record only path, byte count, SHA-256, and elapsed time.

- [ ] **Step 5: Verify cleanup and Agent routing**

Confirm there are no `auth-*.json` files in `%LOCALAPPDATA%\gpttoimage\session-runtime`, one managed Agent block exists, and the output has a valid PNG signature.

- [ ] **Step 6: Run final repository verification**

Run the full test command again and inspect `git diff --check`, `git status --short`, and a secret-pattern scan. Expected: zero test failures, no whitespace errors, and no credential-like repository content.

- [ ] **Step 7: Commit and push**

```powershell
git add .
git commit -m "feat: route image generation through Cockpit accounts"
git push origin main
```

Push only source, tests, specs, plans, and documentation; never the Cockpit file, runtime auth, Agent backup, or generated image.
