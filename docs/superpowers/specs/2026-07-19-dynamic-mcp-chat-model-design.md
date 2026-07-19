# Dynamic MCP Chat Model Design

Date: 2026-07-19

## Goal

Make `chatgpt_bridge.chat` work across Codex model-catalog updates without hard-coding another temporary default model. Calls that omit `model` dynamically select a current eligible text model. Calls that explicitly provide `model` remain strict and are never silently changed.

## Root Cause

`chatgpt-bridge@0.3.0` exposes `chat`, `generate_image`, and `health`, but its MCP chat handler defaults to the literal model `gpt-5.2`. The current ChatGPT-backed Codex upstream rejects that model while accepting models from the current local Codex model catalog. Authentication, health, and MCP registration are otherwise healthy.

## Scope

This feature changes only the MCP launch path and omitted-model behavior of `chatgpt_bridge.chat`.

It does not change:

- Cockpit TXT/JSON account-pool image generation;
- explicit `chat` model semantics;
- `generate_image` arguments or image behavior;
- `health` response content;
- OAuth source or token handling;
- the pinned upstream `chatgpt-bridge@0.3.0` package;
- public MCP tool names.

## Architecture

Add a repository-owned Node.js stdio proxy between Codex and the pinned upstream Bridge MCP process:

```text
Codex MCP client
    -> gpttoimage MCP proxy
        -> chatgpt-bridge@0.3.0 mcp
            -> ChatGPT Codex upstream
```

The proxy is transport-focused. It does not reimplement OAuth, attachment handling, image generation, health, or upstream streaming. It launches the pinned Bridge child process, forwards JSON-RPC messages, and intercepts only the minimum data needed for dynamic chat model selection and accurate tool documentation.

## Installed Files and Launch Configuration

Add the source file:

```text
scripts/chatgpt-bridge-mcp-proxy.mjs
```

The MCP installer copies it into the existing Bridge install directory as:

```text
<InstallDir>\gpttoimage-mcp-proxy.mjs
```

The managed Codex block continues to use the selected `node.exe`, but launches the proxy and passes the pinned Bridge CLI path:

```toml
[mcp_servers.chatgpt_bridge]
command = "<node.exe>"
args = ["<InstallDir>\\gpttoimage-mcp-proxy.mjs", "--cli", "<InstallDir>\\node_modules\\chatgpt-bridge\\dist\\cli.js"]
startup_timeout_sec = 30
tool_timeout_sec = 300
```

The proxy uses `process.execPath` to launch the child with `<cli> mcp`, preserving the same Node runtime selected by the installer.

## Model Catalog Discovery

For an automatic chat call, the proxy resolves the catalog in this order:

1. `GPTTOIMAGE_MODEL_CATALOG`, when set to an absolute test or operator override path.
2. Valid files matching `*-model-catalog.json` in `CODEX_HOME`, when set.
3. Valid files matching `*-model-catalog.json` in `%USERPROFILE%\.codex`.

When multiple valid catalogs exist, select the one with the newest last-write timestamp. Re-read and validate the selected catalog for every automatic chat call, so catalog replacement takes effect without reinstalling or restarting the proxy.

A catalog is eligible only when it is UTF-8 JSON with a top-level `models` array. A model candidate must have:

- a non-empty string `slug`;
- `visibility` equal to `list`;
- `supported_in_api` equal to `true`;
- text in `input_modalities` when that field is present;
- a slug that is not an image model and not an internal review model.

Exclude at minimum slugs beginning with `gpt-image-` or `dall-e-`, and `codex-auto-review`. Deduplicate by exact slug. Sort first by numeric `priority` ascending; entries without a numeric priority sort last. Break ties by slug using ordinal comparison.

The proxy must never inspect or emit OAuth files, Cockpit files, emails, account IDs, session data, or token contents.

## Chat Routing

### Explicit model

If the caller includes the `model` property, forward the request unchanged. This includes a model that is unavailable or malformed. Any resulting upstream error returns to the caller without fallback.

### Omitted model

If the caller omits `model`:

1. Resolve and validate the current model catalog.
2. Build the ordered candidate list.
3. Send the request to the Bridge child with the first candidate inserted as `arguments.model`.
4. If and only if the child returns the specific unsupported-Codex-model error before producing a successful tool result, retry with the next candidate.
5. Stop on the first success or after all candidates are rejected as unsupported.

Do not retry authentication failures, rate limits, quota errors, attachment failures, timeouts, process failures, ordinary upstream errors, or any error whose text does not match the narrow unsupported-model condition. This prevents accidental duplicate chat work.

If the catalog is missing, malformed, or yields no candidates, return a safe MCP tool error and do not let the child fall back to its stale `gpt-5.2` default.

The final tool result remains the upstream Bridge result. The proxy does not prepend model metadata to the assistant's text.

## JSON-RPC Transport

The proxy reads and writes one JSON-RPC object per line over stdio.

- Every client request ID is remapped to a proxy-owned child ID.
- Concurrent requests are tracked independently and restored to their original IDs in responses.
- Notifications are forwarded without IDs.
- Unknown methods and tools are forwarded unchanged.
- Non-JSON stdout from the child is never forwarded as protocol data.
- Child stderr may be forwarded to proxy stderr with bounded buffering, but never to stdout.
- If the child exits, reject pending requests with a generic process error and terminate cleanly.
- Shutdown of proxy stdin closes child stdin; process signals terminate the child.

Only `tools/call` requests whose tool name is `chat` are eligible for model insertion or retry.

## Tool Schema

Intercept successful `tools/list` responses and update only the `chat` tool's model description. It must state:

- omitted model is dynamically selected from the current Codex model catalog;
- explicitly supplied model is used exactly and never replaced.

Remove wording that advertises `gpt-5.2` as the default. Preserve all other tool names, descriptions, schemas, and unknown fields.

## Pass-Through Logic Audit

### `generate_image`

Forward requests and responses byte-for-byte at the parsed JSON-object level except for child-ID remapping. Do not apply model discovery or retry. Cockpit image routing remains separate and still takes precedence for local-subscription image requests unless the user explicitly asks for MCP generation.

### `health`

Forward requests and responses unchanged except for ID remapping. A healthy result proves authentication and upstream reachability only; it does not prove chat-model compatibility or Cockpit account-pool validity.

### `chat`

Preserve `prompt`, `system`, `attachments`, unknown future arguments, and explicit `model`. Automatic calls add only `model`. Attachment path restrictions remain enforced by the upstream Bridge.

## Installer, Verifier, and Uninstaller

`install.ps1` must:

- verify the proxy source exists before mutation;
- install the pinned Bridge as today;
- copy the proxy into `InstallDir` using UTF-8 without BOM;
- generate the managed block with proxy and CLI paths;
- run `doctor` against the upstream CLI;
- run MCP initialize and `tools/list` through the proxy;
- preserve existing config backup and rollback behavior.

`verify.ps1` must:

- verify the proxy file exists;
- verify the managed block contains the same proxy and CLI paths;
- run `doctor` against the upstream CLI;
- run the MCP verifier through the proxy;
- remain read-only.

`uninstall.ps1` continues to remove the whole managed install directory only when `-RemoveFiles` is explicitly supplied, so the installed proxy follows the existing lifecycle without a new deletion rule.

## Agent Guidance

Update the managed Agent instructions and public documentation so other Codex conversations understand:

- callers normally omit `model` and allow the proxy to select dynamically;
- an explicitly requested model remains strict;
- agents must not implement their own fallback loop around the MCP tool;
- `health`, MCP image generation, and Cockpit image generation keep their existing routing boundaries.

## Testing

Use a deterministic fake Bridge MCP child and temporary model catalogs. Automated coverage must prove:

- automatic selection chooses the lowest numeric priority eligible model;
- catalog changes affect the next call without proxy restart;
- unsupported automatic candidates retry in order;
- a successful automatic call stops retries;
- explicit models are forwarded unchanged and never retried;
- missing, malformed, empty, and ineligible catalogs fail safely without calling chat upstream;
- hidden, image, review, non-API, non-text, duplicate, and malformed candidates are excluded;
- unrelated chat errors do not retry;
- prompt, system, attachments, and unknown arguments survive forwarding;
- `generate_image` and `health` are pass-through;
- `tools/list` removes the stale default description and explains dynamic/strict behavior;
- concurrent request IDs cannot collide or cross responses;
- notifications, child exit, stderr, and shutdown remain protocol-safe;
- paths with spaces and non-ASCII characters work;
- installer, verifier, rollback, WhatIf, and uninstall tests cover the proxy path;
- all existing MCP and Cockpit tests remain green.

## Deployment Verification

After automated tests pass:

1. Run `install.ps1` against the current managed MCP installation.
2. Run the installed read-only verifier.
3. Start the installed proxy in a standalone test harness and confirm `tools/list` contains all three tools.
4. Call `health` and require `ok: true`.
5. Call `chat` without a model and require a minimal successful reply.
6. Call `chat` with a deliberately unsupported explicit model and require failure without fallback.
7. Do not perform an MCP image generation solely for this validation; automated pass-through tests cover it without consuming image quota.
8. Update global Agent instructions, then tell the user Codex must restart before existing app-managed MCP processes use the new launch command.

Report only tool status, selected non-secret model slug when useful, test counts, paths, and safe errors. Never report authentication contents.

## Non-Goals

- No persistent model health database or ranking beyond the current catalog priority.
- No silent replacement of explicit models.
- No retries for rate limits, authentication, quota, attachments, timeouts, or generic failures.
- No change to Cockpit account selection or image generation.
- No fork of the upstream Bridge package.
- No modification of installed `node_modules` files.
