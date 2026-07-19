# Cockpit Account Pool Design

> Extension update: [Cockpit JSON Discovery Design](2026-07-19-cockpit-json-discovery-design.md) expands the current source contract from top-level `*.txt` only to top-level `*.txt` and `*.json`. Where this historical design says TXT-only, the extension update takes precedence.

Date: 2026-07-19

## Goal

Extend the existing per-invocation Cockpit image wrapper into a multi-account pool while preserving the installed public entry point and the existing single-account workflow. The pool scans all top-level `*.txt` files in `D:\CodexTools\codexID`, allows each file to contain any number of Cockpit account objects, runs different accounts concurrently, serializes use of the same account, and never exposes account identity or credentials in output.

## Scope

This feature changes only the Cockpit image-generation route. It does not change the Codex MCP installer, MCP authentication source, `chatgpt_bridge.chat`, `chatgpt_bridge.health`, Bridge version, supported image sizes, quality values, or the eight-reference limit.

The installed entry point remains:

```text
D:\CodexTools\gpttoimage-session\generate-current-account.ps1
```

The default account source becomes the non-recursive set of files matching:

```text
D:\CodexTools\codexID\*.txt
```

## Chosen Architecture

Create a new `scripts\CockpitPool.psm1` orchestration module. Keep `scripts\CockpitImage.psm1` focused on one selected account's authentication, Bridge invocation, redaction, runtime cleanup, and refresh write-back.

Responsibilities are divided as follows:

### `scripts\CockpitPool.psm1`

- Enumerate top-level `*.txt` files in the configured account directory.
- Parse Cockpit JSON arrays containing zero or more account objects.
- Validate each entry independently through the existing account-validation rules.
- Skip malformed files and invalid entries while retaining other valid accounts.
- Deduplicate candidates by the internal ChatGPT account claim.
- Select an available account without exposing its identity.
- Queue while all accounts are busy.
- Retry one time with a different account after an eligible first-attempt failure.
- Add non-secret pool metadata to the final result.

### `scripts\CockpitImage.psm1`

- Validate ordinary image arguments.
- Create a restricted temporary Bridge authentication file for one selected account.
- Invoke the Bridge `image` command.
- Redact credentials and account metadata from diagnostics.
- Inspect refreshed Bridge authentication after the child process exits.
- Merge refreshed fields into the selected source entry without overwriting other accounts.
- Remove only the selected account's managed runtime authentication files.

### `scripts\Invoke-CockpitImage.ps1`

- Remain the public PowerShell entry point.
- Import both modules.
- Forward the existing image arguments and the new pool-selection arguments.
- Emit one compact success JSON object to stdout or one redacted error JSON object to stderr.

### `install-cockpit-wrapper.ps1`

- Install `CockpitPool.psm1` in addition to the existing module and entry script.
- Keep installation idempotent.
- Update only the marked Cockpit Agent block.
- Preserve and back up all pre-existing Agent instructions.

## Public Interface

The following existing parameters remain unchanged:

```text
-Prompt <string>
-Out <absolute PNG path>
-Size <1024x1024|1024x1536|1536x1024|auto>
-Quality <low|medium|high|auto>
-Reference <string[] with at most eight values>
-DryRun
```

Add:

```text
-AccountDirectory <absolute directory path>
-AccountFile <absolute TXT path>
-AccountIndex <one-based integer>
-QueueTimeoutSeconds <positive integer>
```

Defaults:

```text
AccountDirectory: D:\CodexTools\codexID
QueueTimeoutSeconds: 600
RuntimeDirectory: %LOCALAPPDATA%\gpttoimage\session-runtime
```

Selection semantics:

- With no account selector, scan the top level of `AccountDirectory` for all `*.txt` files.
- With `AccountFile`, restrict candidates to that file.
- With `AccountFile` and `AccountIndex`, select exactly that one-based array entry.
- `AccountIndex` without `AccountFile` is invalid.
- Keep `CockpitPath` as a backward-compatible alias for `AccountFile`.
- A legacy one-account `codexID.txt` remains valid without changes.
- An explicitly selected account is never replaced by a different account after failure.

## Pool Discovery and Validation

Each source file must be UTF-8 JSON with a top-level array. The array may be empty and may contain any number of entries.

Automatic discovery behavior:

- A missing account directory is an error.
- A malformed JSON file or non-array top level is skipped and counted as one invalid file.
- An invalid array entry is skipped and counted as one invalid entry.
- Valid entries from the same file remain available when another entry is invalid.
- Duplicate account claims are represented once in the pool and counted as duplicates. Before candidate randomization, choose the canonical duplicate source by normalized full path and then original array position so refresh write-back has one deterministic destination. This tie-break does not give a unique account priority over other unique accounts.
- File names do not encode priority or identity.
- Candidate order is randomized per request so a consistently free first file does not receive all traffic.
- Automatic discovery fails only when it produces zero valid unique accounts.

Explicit selection behavior:

- A missing or non-TXT `AccountFile` is an error.
- A malformed selected file is an error.
- An out-of-range `AccountIndex` is an error.
- An invalid explicitly selected entry is an error.
- `AccountFile` without `AccountIndex` skips invalid entries and automatically selects among the valid unique accounts in that file; eligible failure may retry once within that same file.
- `AccountFile` with `AccountIndex` is an exact-account selection and never switches entries after failure.
- Explicit failures do not fall back to directory-wide discovery.

## Account Identity and Locks

Use the validated internal ChatGPT account claim only as an in-memory identity. Derive mutex and directory names from a SHA-256 hash of that identity. Never include the clear identity in a path, mutex name, result, log, or diagnostic message.

Use two lock layers:

1. An account mutex keyed by the account-identity hash. It is held for the full Bridge attempt, refresh inspection, and write-back. The same account therefore remains serialized even if duplicated in multiple files.
2. A source-file mutex keyed by the normalized source path. It is held only while re-reading, merging, and atomically replacing that TXT file. Different accounts from one file can generate concurrently and serialize only during their short write-back sections.

Different unique accounts can hold their account mutexes and invoke Bridge concurrently.

## Queueing and Rescan

Automatic selection attempts an immediate non-blocking acquire on randomized candidates. If every candidate is busy, it waits until one becomes available or `QueueTimeoutSeconds` elapses.

While waiting, rescan the account source periodically so newly added, removed, or repaired TXT files affect the pending request. Before using a lock that was acquired for a candidate, re-read and revalidate the source entry. If it no longer represents the candidate, release the lock and continue selection.

The default queue timeout is 600 seconds. Timeout returns a redacted pool-busy error and does not identify candidates.

## Runtime Isolation

Derive a per-account runtime directory beneath the configured runtime root:

```text
%LOCALAPPDATA%\gpttoimage\session-runtime\<account-hash>\
```

Each account invocation may remove only managed `auth-*.json` files within its own hashed directory. This prevents concurrently running accounts from deleting each other's temporary authentication files.

The existing current-user-only ACL and managed filename checks remain mandatory.

## Attempt and Retry Semantics

Automatic mode allows at most two Bridge attempts:

1. Select and invoke one available account.
2. If the first attempt fails and the requested output file does not exist, select one different, previously untried account and retry once.
3. Stop after the second failure.

Do not retry when:

- The first attempt created the output path, even if Bridge returned an error.
- No different valid account is available before the remaining queue deadline.
- The caller explicitly selected an account.
- Argument validation failed before an account was selected.

Both attempts use the same prompt, references, size, quality, and output path. The overall queue deadline includes the time spent waiting before both attempts. A failed attempt may still persist a valid Bridge authentication rotation before its account lock is released.

## Refresh Write-Back

A candidate retains its source file path, original array position, validated account identity, and a fingerprint of the target entry's authentication fields.

After Bridge exits:

1. Validate the refreshed temporary authentication object.
2. Acquire the source-file mutex.
3. Re-read and parse the latest source array.
4. Locate exactly one entry with the same validated internal account claim; do not rely on the old array position.
5. Confirm the target entry's authentication fingerprint still matches the version read for this attempt. Changes to other accounts or unrelated metadata do not block the merge.
6. If the target entry is missing, duplicated, invalid, or independently changed, skip write-back.
7. Otherwise replace only `id_token`, `access_token`, `refresh_token`, `account_id`, and `last_refresh`.
8. Preserve the array shape, all other entries, and all unrelated Cockpit metadata.
9. Write UTF-8 without BOM to a same-directory temporary file and atomically replace the source file.

Return one of the existing non-secret statuses: `Unchanged`, `Updated`, or `SkippedSourceChanged`.

## Dry Run and Results

Pool dry-run validates arguments and scans the selected source without invoking Bridge, creating an output PNG, creating runtime authentication, or acquiring account execution locks.

Automatic dry-run result:

```json
{
  "ok": true,
  "dry_run": true,
  "files_scanned": 3,
  "valid_accounts": 5,
  "invalid_files": 1,
  "invalid_entries": 2,
  "duplicate_accounts": 1
}
```

Successful image result preserves existing Bridge fields and adds:

```json
{
  "attempts": 1,
  "retry_used": false,
  "pool_valid_accounts": 5,
  "auth_update": "Unchanged"
}
```

When one retry occurs, return `attempts: 2` and `retry_used: true`. Do not return source paths, source filenames, array indexes, account IDs, emails, tokens, session data, mutex names, account hashes, or runtime-auth paths.

If two attempts fail, the final error may include two length-limited redacted diagnostic summaries labeled only by attempt number. It must not include account identity.

## Agent Routing

The installed Cockpit Agent block must state:

- Local-subscription/current-account image generation uses the account-pool wrapper by default.
- The wrapper scans top-level TXT files in `D:\CodexTools\codexID` and accepts multiple accounts per file.
- Different accounts may run concurrently; the same account remains serialized.
- `chatgpt_bridge.chat` and `chatgpt_bridge.health` remain MCP tools.
- Explicit MCP image requests still use `chatgpt_bridge.generate_image`.
- A pool failure must not silently fall back to MCP, another image service, or more retries than the pool contract permits.
- No credential or account identity may be printed, copied, summarized, or logged.

## Documentation

Update `README.md`, `docs\ARCHITECTURE.md`, `docs\API.md`, `docs\TROUBLESHOOTING.md`, `SECURITY.md`, and `examples\prompts.md` to replace the one-account-only contract with the account-pool contract. Keep the distinction between the MCP route and Cockpit route explicit.

Documentation must include automatic pool invocation, pool dry-run, explicit `AccountFile` plus one-based `AccountIndex`, queue timeout behavior, retry limits, concurrent-account behavior, invalid-entry skipping, non-recursive scanning, and refresh merge semantics.

## Testing Strategy

Implementation follows test-driven development. Every new production behavior is preceded by a test that fails for the expected missing behavior.

Automated coverage must include:

- Multiple top-level TXT files and multiple accounts per file.
- Non-recursive discovery.
- Malformed JSON, non-array files, empty arrays, and partially invalid arrays.
- Duplicate-account deduplication across and within files.
- Explicit file and one-based index selection.
- Backward-compatible one-account file and `CockpitPath` alias behavior.
- Account mutex serialization across processes, including duplicate sources.
- Real parallel execution of different fake accounts.
- Per-account runtime isolation and cleanup.
- Queue wait, account release, source rescan, and configurable timeout.
- A single retry with a different account after eligible failure.
- No retry when an output file exists.
- No fallback for explicit selection.
- Concurrent refresh merges for two accounts in the same file.
- Write-back skip when the selected account changes or disappears.
- Preservation of unrelated metadata and other entries.
- Redaction of credentials, email, account ID, paths, hashes, and session data.
- Public wrapper parameter forwarding and compact JSON output.
- Installer copying both modules, updating Agent routing, preserving unrelated instructions, and remaining idempotent.
- All existing MCP and Cockpit tests remaining green.

## Deployment Verification

After automated tests pass:

1. Re-run `install-cockpit-wrapper.ps1` to deploy the entry script, both modules, and the updated Agent block. The installer creates an Agent backup before changing it.
2. Run installed pool `-DryRun` and report only aggregate counts.
3. If at least two valid unique accounts are available, launch two low-quality image requests concurrently with different output paths under:

   ```text
   D:\Downloads\gpttoimage-tests\account-pool-20260719\
   ```

4. Report only output paths, file sizes, non-secret timings, aggregate pool state, and pass/fail status.
5. Never include Cockpit contents, account identity, credentials, runtime-auth files, or generated images in Git.

## Non-Goals

- No persistent usage database, account ranking, quota tracker, health score, or GUI.
- No recursive directory scan.
- No more than one automatic retry.
- No automatic fallback to MCP or another image service.
- No changes to Bridge upstream behavior or supported image parameters.
- No account identity in public output, even for debugging.
