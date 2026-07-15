# Global Agent Image Tool Prompt Design

## Goal

Update the global Codex agent instructions at `C:\Users\xun\.codex\AGENTS.md` so future Codex tasks know that this machine has a working `chatgpt_bridge` MCP service and may use it for image generation when appropriate.

## Scope

Add one focused section named `Local ChatGPT Bridge Image Generation`. Preserve every existing instruction in the file and make no changes to OAuth files, MCP configuration, installed packages, or generated images.

## Agent behavior

The new section will state:

1. This machine has the `chatgpt_bridge` MCP service configured.
2. When a user asks for image generation or reference-guided image creation, the agent may call `chatgpt_bridge.generate_image` when the tool is available and appropriate.
3. Prefer this tool when the user explicitly asks to use the local ChatGPT subscription or web-backed image generator.
4. Respect an explicit request to use another image tool and follow any higher-priority tool or skill instruction.
5. `generate_image` accepts required `prompt` plus optional absolute `out`, `size`, `quality`, and up to eight `references` entries.
6. Use an absolute output path selected according to the existing file-placement rules instead of relying on the bridge process working directory.
7. `chatgpt_bridge.health` may be used to diagnose authentication or availability; it does not need to run before every successful generation.
8. `chatgpt_bridge.chat` may be used for subscription-backed chat with optional local or URL attachments.
9. Never request, reveal, copy, or log OAuth token contents.
10. If the tools are unavailable, tell the user to restart Codex or run `verify.ps1` from the `Deng919/gpttoimage` project; do not silently claim an image was generated.

## Supported image parameters

- `size`: `1024x1024`, `1024x1536`, `1536x1024`, or `auto`.
- `quality`: `low`, `medium`, `high`, or `auto`.
- `references`: local paths, URLs, or data URLs; maximum eight.

## Safety and precedence

The prompt is advisory capability routing. It does not override system, developer, skill, or explicit user instructions. It does not include the local OAuth path, token values, or other secrets. The agent must report tool errors honestly and must not treat a missing tool as a successful generation.

## Verification

After editing:

1. Confirm the new heading appears exactly once.
2. Confirm all pre-existing `AGENTS.md` sections remain byte-for-byte present around the insertion.
3. Scan the inserted text for credential-like values and personal installation paths.
4. Re-read the final section to confirm tool names, parameter enums, reference limit, precedence, and failure guidance.
5. Tell the user that newly started Codex tasks will pick up the global instruction.
