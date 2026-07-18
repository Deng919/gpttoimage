# Cockpit Account Image Wrapper Design

## Goal

Add a per-invocation image-generation wrapper that always reads the current Cockpit account export from `D:\CodexTools\codexID\codexID.txt`. Replacing that file changes the account used by the next image generation without restarting Codex.

## Input contract

The input is UTF-8 JSON in Cockpit export format: a top-level array containing exactly one target-account object. The object must contain non-empty string values for:

- `id_token`
- `access_token`
- `refresh_token`
- `account_id`
- `last_refresh`

Other Cockpit fields such as `email`, `type`, and `expired` are preserved but never printed. The wrapper derives expiry from the JWT `exp` claim rather than trusting Cockpit's display-oriented `expired` field.

Zero accounts, multiple accounts, malformed JSON, a malformed JWT, or inconsistent account IDs cause a clear failure before the bridge is started. No credential value appears in output or logs.

## Components and locations

- Repository source: `scripts/Invoke-CockpitImage.ps1` in `Deng919/gpttoimage`.
- Repository tests: `tests/run-cockpit-tests.ps1` with fake token strings and a fake bridge executable.
- Installed wrapper: `D:\CodexTools\gpttoimage-session\generate-current-account.ps1`.
- Account source: `D:\CodexTools\codexID\codexID.txt`.
- Ephemeral runtime auth: a unique file below `%LOCALAPPDATA%\gpttoimage\session-runtime`, removed in `finally`.
- Existing bridge CLI: `D:\Desktop\AI\chatgpt-bridge\node_modules\chatgpt-bridge\dist\cli.js`.

The repository never contains Cockpit exports, real tokens, generated runtime auth files, or generated images.

## Per-call data flow

1. Acquire a current-user named mutex so two image requests cannot rotate the same refresh token concurrently.
2. Read and parse the latest Cockpit file.
3. Require exactly one account and validate the required field names and non-empty string types.
4. Decode JWT payloads only in memory. Confirm the access token carries a ChatGPT account ID and that it matches `account_id`.
5. Build a temporary bridge-compatible object:

   ```json
   {
     "auth_mode": "chatgpt",
     "tokens": {
       "id_token": "<in-memory value>",
       "access_token": "<in-memory value>",
       "refresh_token": "<in-memory value>",
       "account_id": "<in-memory value>"
     },
     "last_refresh": "<in-memory value>"
   }
   ```

6. Write it to a uniquely named temporary file and restrict access to the current Windows user.
7. Set `CHATGPT_BRIDGE_AUTH_FILE` only in the child process environment and invoke the existing `chatgpt-bridge image` command with required `prompt`, absolute `out`, and validated optional `size`, `quality`, and reference arguments. When local references are present, require one filesystem root and use their smallest common directory as the child working directory so the upstream attachment-root guard permits them.
8. After the bridge exits, inspect the temporary auth file. If the bridge rotated tokens, atomically update only `id_token`, `access_token`, `refresh_token`, `account_id`, and `last_refresh` in the original Cockpit object. Preserve all other fields and the one-element array shape. Before write-back, confirm the source file still has the exact bytes read at the start of the call. If the user replaced it while generation was running, skip write-back so the newly selected account is never overwritten.
9. Delete the temporary auth file in `finally`, on success and failure, then release the mutex.

The wrapper reads the Cockpit file on every invocation, so replacing it takes effect on the next call without restarting Codex.

## Refresh and expiry behavior

The current Cockpit format includes a refresh token. If the access token is stale, the bridge may refresh the temporary auth file. A successful rotation is written back atomically to the Cockpit file so the new refresh token is not lost.

If both the access token and refresh token are unusable, the wrapper stops and tells the user to replace `codexID.txt`. It does not fall back to `%USERPROFILE%\.codex\auth.json`, preventing accidental use of the wrong account.

## Command interface

The installed PowerShell wrapper accepts:

- `-Prompt <string>`: required.
- `-Out <absolute PNG path>`: required.
- `-Size`: `1024x1024`, `1024x1536`, `1536x1024`, or `auto`.
- `-Quality`: `low`, `medium`, `high`, or `auto`.
- `-Reference <string[]>`: zero to eight local paths, URLs, or data URLs.
- `-DryRun`: validates and identifies only non-secret account metadata; it never calls upstream or prints credentials.

The command returns the generated image path and bridge status, not authentication material.

## Agent routing

Update the global `C:\Users\xun\.codex\AGENTS.md` image-generation section so that, when the user requests the local ChatGPT subscription/web-backed generator, the agent calls the installed Cockpit wrapper. The wrapper is preferred over the default `chatgpt_bridge.generate_image` route because it re-reads the target account for every image.

Higher-priority instructions and explicit user tool choices still win. If the wrapper is absent or validation fails, the agent reports the error and does not silently use another account.

The global prompt must never include credential values. It may include only the wrapper path, Cockpit source path, parameter names, and failure guidance.

## Security

- Never print or log token, session, email, or account-ID values.
- Never pass credentials on a command line.
- Never send Cockpit contents to search, diagnostics, Git, or external services other than the intended ChatGPT authentication and image endpoints used by the bridge.
- Restrict temporary auth files to the current Windows user and use unique unpredictable names.
- Delete temporary auth files in all exit paths and remove stale files left by a prior crash before starting.
- Use atomic replacement when writing refreshed Cockpit credentials.
- Create a timestamped backup of the global Agent prompt before modifying it.
- Do not make a backup copy of `codexID.txt` during normal operation because that would multiply long-lived credentials.

## Testing

Automated tests use synthetic JWT-shaped strings and a fake bridge process. They cover:

1. Valid one-account Cockpit input.
2. Empty and multi-account arrays.
3. Missing required fields and malformed JSON/JWT.
4. Account-ID mismatch.
5. Supported size, quality, output, and reference validation.
6. Fresh re-read after replacing the Cockpit file.
7. Temporary-file ACL creation and unconditional cleanup.
8. Successful no-refresh invocation.
9. Simulated token rotation written back while preserving Cockpit metadata.
10. Bridge failure with no token leakage and no leftover runtime auth.
11. Concurrent-call serialization.

After automated tests pass, run one real low-quality image generation using the current Cockpit file and an absolute output under `D:\Downloads\gpttoimage-tests\<date>`. Report only health status, output path, image hash, and non-secret timing information.

## Rollback

Rollback consists of restoring the timestamped global `AGENTS.md` backup and removing `D:\CodexTools\gpttoimage-session`. The Cockpit source file is never deleted during rollback.
