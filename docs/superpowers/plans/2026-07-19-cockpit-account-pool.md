# Cockpit Account Pool Implementation Plan

> Extension update: [Cockpit JSON Discovery Plan](2026-07-19-cockpit-json-discovery.md) expands the current source contract from top-level `*.txt` only to top-level `*.txt` and `*.json`. Where this historical plan says TXT-only, the extension update takes precedence.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a safe multi-account Cockpit pool in front of the existing single-account image flow, with parallel unique accounts, per-account isolation, bounded queueing, one eligible retry, merged refresh write-back, and no identity disclosure.

**Architecture:** `CockpitPool.psm1` discovers, validates, deduplicates, locks, queues, and retries account candidates. `CockpitImage.psm1` remains responsible for one selected account's Bridge invocation, temporary authentication, redaction, and refresh merge. The installed `generate-current-account.ps1` keeps its path and becomes a thin pool entry point.

**Tech Stack:** Windows PowerShell 5.1, Node.js 22, `chatgpt-bridge@0.3.0`, self-contained PowerShell test harnesses, fake Node Bridge fixtures, Git.

---

## File Structure

- Create `scripts/CockpitPool.psm1`: account discovery, selection, mutex queueing, retry orchestration, and aggregate results.
- Modify `scripts/CockpitImage.psm1`: reusable document reader, selected-entry fingerprinting, selected-account invocation, per-entry refresh merge, and legacy one-account adapter.
- Modify `scripts/Invoke-CockpitImage.ps1`: public pool parameters and compact JSON output.
- Modify `install-cockpit-wrapper.ps1`: copy the pool module and update Agent routing text.
- Modify `tests/run-cockpit-tests.ps1`: discovery, write-back, locking, queueing, retry, wrapper, installer, and regression tests.
- Modify `tests/fixtures/fake-image-bridge.mjs`: deterministic delay, failure, output-on-failure, and capture controls needed by pool tests.
- Modify `README.md`, `docs/ARCHITECTURE.md`, `docs/API.md`, `docs/TROUBLESHOOTING.md`, `SECURITY.md`, and `examples/prompts.md`: replace the single-account-only Cockpit contract with the approved pool contract.

### Task 1: Multi-account document primitives

**Files:**

- Modify: `tests/run-cockpit-tests.ps1`
- Modify: `scripts/CockpitImage.psm1`

- [ ] **Step 1: Write failing document and fingerprint tests**

Add tests that invoke private module functions in module scope:

```powershell
$imageModule = Get-Module CockpitImage
$document = & $imageModule { param($Path) Read-CockpitDocument -Path $Path } $path
Assert-Equal 2 @($document.Document).Count 'document reader must preserve multiple entries'

$firstFingerprint = & $imageModule { param($Account) Get-CockpitAccountFingerprint -Account $Account } $document.Document[0]
$sameFingerprint = & $imageModule { param($Account) Get-CockpitAccountFingerprint -Account $Account } $document.Document[0]
Assert-Equal $firstFingerprint $sameFingerprint 'fingerprint must be deterministic'
```

Cover strict UTF-8, malformed JSON, non-array top level, empty array, multiple entries, and a fingerprint change when any of the five authentication fields changes.

- [ ] **Step 2: Run the Cockpit tests and verify RED**

Run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-cockpit-tests.ps1
```

Expected: new tests fail because `Read-CockpitDocument` and `Get-CockpitAccountFingerprint` do not exist.

- [ ] **Step 3: Implement document and fingerprint primitives**

Add private functions with these contracts:

```powershell
Read-CockpitDocument -Path <absolute TXT path>
# Returns Path, RawBytes, RawHash, and Document as an array without validating entries.

Get-CockpitAccountFingerprint -Account <validated account object>
# SHA-256 of the five authentication fields joined with unambiguous length prefixes.
```

Refactor `Read-CockpitAccount` to call `Read-CockpitDocument`, retain its exact-one-account compatibility rule, then call `Assert-CockpitAccount` as before.

- [ ] **Step 4: Run the Cockpit tests and verify GREEN**

Run the same command. Expected: all existing tests plus new document tests pass.

- [ ] **Step 5: Commit the primitive refactor**

```powershell
git add scripts/CockpitImage.psm1 tests/run-cockpit-tests.ps1
git commit -m "refactor: expose Cockpit document primitives"
```

### Task 2: Pool discovery and explicit selection

**Files:**

- Create: `scripts/CockpitPool.psm1`
- Modify: `tests/run-cockpit-tests.ps1`

- [ ] **Step 1: Write failing pool discovery tests**

Create fixtures under a per-test temporary directory and test private module function:

```powershell
$snapshot = & $poolModule {
    param($Directory, $File, $Index)
    Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File -AccountIndex $Index
} $root $null $null
```

Assert:

- top-level `*.txt` files are scanned and subdirectories are ignored;
- multiple accounts in one array remain candidates;
- malformed and non-array files increment `InvalidFiles`;
- invalid entries increment `InvalidEntries` without hiding valid siblings;
- duplicate account claims produce one candidate and increment `DuplicateAccounts`;
- canonical duplicate source is deterministic by normalized full path and array index;
- `AccountFile` restricts the candidate set;
- one-based `AccountIndex` selects exactly one entry;
- `AccountIndex` without `AccountFile`, non-TXT files, missing files, malformed selected files, invalid selected entries, and out-of-range indexes fail safely;
- no error or result contains token, email, clear account ID, or session data.

- [ ] **Step 2: Run the Cockpit tests and verify RED**

Expected: failure because `CockpitPool.psm1` and `Get-CockpitPoolSnapshot` do not exist.

- [ ] **Step 3: Implement pool discovery**

Import `CockpitImage.psm1` and implement private functions:

```powershell
Get-CockpitPoolAccountKey -AccountId <string>
# Returns SHA-256 uppercase hex and never the input identity.

Read-CockpitPoolFile -Path <absolute TXT path>
# Returns valid candidates and aggregate invalid-entry counts.

Get-CockpitPoolSnapshot `
  -AccountDirectory <absolute directory> `
  [-AccountFile <absolute TXT>] `
  [-AccountIndex <one-based int>] `
  [-ExcludedAccountKeys <string[]>]
# Returns Candidates plus FilesScanned, ValidAccounts, InvalidFiles,
# InvalidEntries, and DuplicateAccounts.
```

Candidate objects contain `Account`, `AccountKey`, `SourcePath`, `SourceIndex`, and `OriginalFingerprint` only for internal orchestration. Export only `Invoke-CockpitPoolImage`; tests access private helpers through module scope.

- [ ] **Step 4: Run tests and verify GREEN**

Expected: all discovery and existing tests pass.

- [ ] **Step 5: Commit discovery**

```powershell
git add scripts/CockpitPool.psm1 tests/run-cockpit-tests.ps1
git commit -m "feat: discover Cockpit account pools"
```

### Task 3: Per-entry refresh merge

**Files:**

- Modify: `scripts/CockpitImage.psm1`
- Modify: `tests/run-cockpit-tests.ps1`

- [ ] **Step 1: Write failing merge tests**

Add tests for:

- refreshing the second account in a two-account file while preserving the first account and all metadata;
- locating the target by internal account claim after array reordering;
- two independent account refreshes merging serially into the same file;
- skipping write-back when the target entry changed, disappeared, became invalid, or was duplicated;
- changes to another account not causing a skip;
- UTF-8 without BOM and atomic replacement;
- result status limited to `Updated`, `Unchanged`, or `SkippedSourceChanged`.

Call the wished-for private API:

```powershell
$result = & $imageModule {
    param($SourcePath, $AccountKey, $Fingerprint, $AuthPath)
    Update-CockpitAccountEntryFromBridgeAuth `
      -SourcePath $SourcePath `
      -AccountKey $AccountKey `
      -OriginalFingerprint $Fingerprint `
      -BridgeAuthPath $AuthPath
} $path $key $fingerprint $authPath
```

- [ ] **Step 2: Run tests and verify RED**

Expected: new merge tests fail because `Update-CockpitAccountEntryFromBridgeAuth` does not exist.

- [ ] **Step 3: Implement file-locked merge**

Add:

```powershell
Get-CockpitSourceMutexName -SourcePath <absolute path>
Update-CockpitAccountEntryFromBridgeAuth `
  -SourcePath <absolute path> `
  -AccountKey <SHA-256 hex> `
  -OriginalFingerprint <SHA-256 hex> `
  -BridgeAuthPath <managed auth file>
```

Acquire the path-keyed mutex, re-read the latest array, validate entries, match exactly one account whose hashed internal claim equals `AccountKey`, compare its fingerprint, update only the five fields, write a same-directory UTF-8 temporary file, and atomically replace the source.

Retain `Update-CockpitAccountFromBridgeAuth` as a legacy adapter for current one-account tests and module consumers.

- [ ] **Step 4: Run tests and verify GREEN**

Expected: merge and legacy write-back tests pass.

- [ ] **Step 5: Commit write-back support**

```powershell
git add scripts/CockpitImage.psm1 tests/run-cockpit-tests.ps1
git commit -m "feat: merge Cockpit account refreshes safely"
```

### Task 4: Selected-account invocation and runtime isolation

**Files:**

- Modify: `scripts/CockpitImage.psm1`
- Modify: `tests/run-cockpit-tests.ps1`
- Modify: `tests/fixtures/fake-image-bridge.mjs`

- [ ] **Step 1: Write failing selected-account tests**

Test the private API:

```powershell
Invoke-CockpitSelectedAccountImage `
  -Prompt 'pool test' -Out $out -Size 1024x1024 -Quality low `
  -Reference @() -Candidate $candidate -RuntimeRoot $runtimeRoot `
  -NodePath $node -BridgeCliPath $bridge
```

Assert it creates authentication only beneath `RuntimeRoot\<AccountKey>`, cleans only that account directory, preserves another account's managed auth file, passes prompt by stdin, returns `auth_update`, and redacts token, email, account ID, source path, account hash, and runtime path from failures.

- [ ] **Step 2: Run tests and verify RED**

Expected: failure because `Invoke-CockpitSelectedAccountImage` does not exist.

- [ ] **Step 3: Implement selected-account invocation**

Extract the current Bridge body from `Invoke-CockpitImage` into `Invoke-CockpitSelectedAccountImage`. Derive the runtime leaf solely from the validated hex `Candidate.AccountKey`. Call `Update-CockpitAccountEntryFromBridgeAuth` after Bridge execution, including failure paths where refreshed auth remains valid.

Make legacy `Invoke-CockpitImage` build a single candidate from `Read-CockpitAccount`, acquire the same account-keyed mutex used by the pool, and delegate to the selected-account function.

- [ ] **Step 4: Run tests and verify GREEN**

Expected: selected-account, legacy invocation, cleanup, refresh, and redaction tests pass.

- [ ] **Step 5: Commit selected-account execution**

```powershell
git add scripts/CockpitImage.psm1 tests/run-cockpit-tests.ps1 tests/fixtures/fake-image-bridge.mjs
git commit -m "refactor: isolate Cockpit account image attempts"
```

### Task 5: Account locks, queueing, rescan, and retry

**Files:**

- Modify: `scripts/CockpitPool.psm1`
- Modify: `tests/run-cockpit-tests.ps1`
- Modify: `tests/fixtures/fake-image-bridge.mjs`

- [ ] **Step 1: Write failing orchestration tests**

Add process-level tests that prove:

- duplicate sources for one account serialize through one account-key mutex;
- two different accounts enter the fake Bridge concurrently;
- a waiting request proceeds when one held account mutex is released;
- a newly added valid TXT is discovered while waiting;
- queue timeout produces a pool-busy error without identity;
- an eligible first failure retries exactly once with a different account;
- a first failure that created the output never retries;
- exact `AccountFile + AccountIndex` selection never switches accounts;
- a second failure stops with two attempt-number summaries;
- the same overall deadline is used for both selections.

Use short test-only `QueueTimeoutSeconds` values and fake-Bridge capture files containing synthetic account labels only. Never use real credentials in fixtures.

- [ ] **Step 2: Run tests and verify RED**

Expected: failures because pool selection and invocation orchestration are missing.

- [ ] **Step 3: Implement pool orchestration**

Implement and export:

```powershell
Invoke-CockpitPoolImage `
  -Prompt <string> -Out <absolute PNG> `
  [-Size <enum>] [-Quality <enum>] [-Reference <string[]>] [-DryRun] `
  -AccountDirectory <absolute directory> `
  [-AccountFile <absolute TXT>] [-AccountIndex <one-based int>] `
  -QueueTimeoutSeconds <positive int> `
  -RuntimeRoot <absolute directory> `
  -NodePath <absolute executable> `
  -BridgeCliPath <absolute CLI>
```

Private selection creates `Local\gpttoimage-account-<AccountKey>` mutexes, tries randomized candidates with `WaitOne(0)`, rescans every 250 ms while all are busy, and returns a candidate plus a held mutex. Always release and dispose mutexes in `finally`.

Dry-run returns only aggregate counters. Normal mode keeps one deadline, excludes attempted keys, performs at most two selected-account calls, checks output existence before retry, and adds `attempts`, `retry_used`, and `pool_valid_accounts` to success.

- [ ] **Step 4: Run tests and verify GREEN**

Expected: all orchestration and legacy tests pass with demonstrated distinct-account overlap.

- [ ] **Step 5: Commit orchestration**

```powershell
git add scripts/CockpitPool.psm1 tests/run-cockpit-tests.ps1 tests/fixtures/fake-image-bridge.mjs
git commit -m "feat: schedule concurrent Cockpit accounts"
```

### Task 6: Public wrapper and installer

**Files:**

- Modify: `scripts/Invoke-CockpitImage.ps1`
- Modify: `install-cockpit-wrapper.ps1`
- Modify: `tests/run-cockpit-tests.ps1`

- [ ] **Step 1: Write failing wrapper and installer tests**

Assert the public wrapper supports `AccountDirectory`, `AccountFile`, `AccountIndex`, `QueueTimeoutSeconds`, and the `CockpitPath` alias; emits only compact JSON; and defaults to `D:\CodexTools\codexID`.

Assert the installer copies `CockpitPool.psm1`, remains idempotent, and its Agent block states top-level TXT scanning, multiple accounts per file, distinct-account concurrency, same-account serialization, and MCP routing boundaries.

- [ ] **Step 2: Run tests and verify RED**

Expected: wrapper and installer assertions fail because pool forwarding and pool deployment are absent.

- [ ] **Step 3: Update wrapper and installer**

The entry script imports `CockpitImage.psm1` and `CockpitPool.psm1`, validates selector combinations, invokes `Invoke-CockpitPoolImage`, and retains the existing safe JSON catch block.

The installer verifies all three source files exist, copies both modules plus the entry script, and updates only the managed Agent block.

- [ ] **Step 4: Run tests and verify GREEN**

Expected: wrapper, installer, idempotency, and all preceding tests pass.

- [ ] **Step 5: Commit public integration**

```powershell
git add scripts/Invoke-CockpitImage.ps1 install-cockpit-wrapper.ps1 tests/run-cockpit-tests.ps1
git commit -m "feat: expose the Cockpit account pool"
```

### Task 7: Documentation and secret hygiene

**Files:**

- Modify: `README.md`
- Modify: `docs/ARCHITECTURE.md`
- Modify: `docs/API.md`
- Modify: `docs/TROUBLESHOOTING.md`
- Modify: `SECURITY.md`
- Modify: `examples/prompts.md`

- [ ] **Step 1: Update all user-facing contracts**

Document non-recursive `*.txt` scanning, multiple entries per file, invalid-entry skipping, duplicate deduplication, automatic mode, exact file/index mode, 600-second queueing, parallel unique accounts, serialized duplicates, per-account runtime isolation, one eligible retry, merged refresh write-back, aggregate dry-run, and identity-free results.

- [ ] **Step 2: Run documentation consistency checks**

Run `rg` checks for stale phrases such as `exactly one account`, verify every `verify.ps1` mention remains MCP-only, verify every Cockpit check uses pool `-DryRun`, and check all relative Markdown links and code fences.

Expected: no stale one-account-only user contract and no broken links or fences.

- [ ] **Step 3: Commit documentation**

```powershell
git add README.md docs/ARCHITECTURE.md docs/API.md docs/TROUBLESHOOTING.md SECURITY.md examples/prompts.md
git commit -m "docs: explain Cockpit account pool generation"
```

### Task 8: Full verification, deployment, and real concurrency check

**Files:**

- Deploy: `D:\CodexTools\gpttoimage-session\generate-current-account.ps1`
- Deploy: `D:\CodexTools\gpttoimage-session\CockpitImage.psm1`
- Deploy: `D:\CodexTools\gpttoimage-session\CockpitPool.psm1`
- Back up and modify: `%USERPROFILE%\.codex\AGENTS.md`
- Generate only when at least two valid accounts exist: `D:\Downloads\gpttoimage-tests\account-pool-20260719\pool-a.png` and `pool-b.png`

- [ ] **Step 1: Run the full automated suite**

```powershell
npm.cmd test
```

Expected: all MCP, legacy Cockpit, and new pool tests pass with zero failures.

- [ ] **Step 2: Run repository hygiene checks**

Run `git diff --check`, inspect `git status --short`, scan changed content for JWT-shaped strings, and review the complete diff. Expected: only intended source, tests, docs, spec, and plan changes; no credentials, runtime auth, or generated PNGs.

- [ ] **Step 3: Deploy the wrapper and Agent block**

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-cockpit-wrapper.ps1
```

Expected: both modules and the entry script are installed, and an Agent backup is reported if the managed block changed.

- [ ] **Step 4: Run installed pool dry-run**

```powershell
powershell -NoProfile -ExecutionPolicy Bypass `
  -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 `
  -Prompt "dry-run" `
  -Out D:\Downloads\gpttoimage-tests\account-pool-20260719\dry-run.png `
  -DryRun
```

Expected: aggregate counts only; no output PNG and no identity or credentials.

- [ ] **Step 5: Conditionally verify real parallel generation**

If dry-run reports at least two valid unique accounts, start two wrapper processes concurrently with `Quality=low`, distinct prompts, and distinct output paths in the approved directory. Wait for both, require zero exit codes and two nonempty PNGs, and report only file paths, sizes, and timings.

If fewer than two valid accounts exist, report that real parallel verification was skipped; do not manufacture or copy account data.

- [ ] **Step 6: Commit any verification-only source corrections, then push**

After rerunning the full suite following any correction, commit only intended repository files and push `main` to `origin`. Never add `D:\CodexTools\codexID`, runtime auth, Agent backups, or generated images.

