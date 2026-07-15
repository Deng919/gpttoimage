# Global Agent Image Tool Prompt Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a safe global Codex instruction that tells future agents when and how to use the local `chatgpt_bridge` MCP image-generation tools.

**Architecture:** Stage a copy of the global `AGENTS.md` inside the writable workspace, patch only the new capability section, validate the staged file against the original, then install it with an exact backup. Verification checks structure, secret hygiene, tool parameters, MCP availability, and preservation of every pre-existing section.

**Tech Stack:** Markdown, Windows PowerShell, Codex global `AGENTS.md`, `chatgpt_bridge` MCP.

---

### Task 1: Stage and validate the prompt change

**Files:**
- Modify: `C:\Users\xun\.codex\AGENTS.md`
- Temporary staging copy: `C:\Users\xun\Documents\Codex\2026-07-15\xian-z\work\global-agent-prompt\AGENTS.md.staged`

- [ ] **Step 1: Record the original file hash and prove the section is absent**

```powershell
$global = 'C:\Users\xun\.codex\AGENTS.md'
$originalHash = (Get-FileHash -LiteralPath $global -Algorithm SHA256).Hash
$original = Get-Content -LiteralPath $global -Raw -Encoding UTF8
if ($original.Contains('# Local ChatGPT Bridge Image Generation')) { exit 2 }
exit 1
```

Expected: exit code `1`, proving the new heading is not already present. Exit code `2` means the operation must stop to avoid duplication.

- [ ] **Step 2: Create a staging copy and insert the exact section**

Append the following text once, preserving the complete original file:

```markdown
# Local ChatGPT Bridge Image Generation

This machine has the `chatgpt_bridge` MCP service configured.

- When a user requests image generation or reference-guided image creation, the agent may call `chatgpt_bridge.generate_image` when that tool is available and appropriate. Prefer it when the user explicitly asks to use the local ChatGPT subscription or web-backed image generator.
- Respect an explicit request to use another image tool, and follow all higher-priority system, developer, tool, plugin, and skill instructions.
- `generate_image` requires `prompt`. Optional parameters are an absolute `out` path, `size`, `quality`, and `references` with at most eight local paths, URLs, or data URLs.
- Supported `size` values are `1024x1024`, `1024x1536`, `1536x1024`, and `auto`. Supported `quality` values are `low`, `medium`, `high`, and `auto`.
- Always pass an absolute `out` path selected according to the file-placement rules instead of relying on the MCP process working directory.
- Use `chatgpt_bridge.health` to diagnose authentication or availability when needed; it does not need to run before every successful generation.
- `chatgpt_bridge.chat` is also available for subscription-backed chat with optional local or URL attachments.
- Never request, reveal, copy, or log OAuth token contents.
- If the tools are unavailable, tell the user to restart Codex or run `verify.ps1` from `https://github.com/Deng919/gpttoimage`. Do not silently claim that an image was generated.
```

- [ ] **Step 3: Validate the staged file before installing it**

```powershell
$heading = '# Local ChatGPT Bridge Image Generation'
$staged = Get-Content -LiteralPath $stagedPath -Raw -Encoding UTF8
if ([regex]::Matches($staged, [regex]::Escape($heading)).Count -ne 1) { throw 'Heading count is not one.' }
if (-not $staged.StartsWith($original)) { throw 'Existing AGENTS.md content changed.' }
$required = @('chatgpt_bridge.generate_image', 'chatgpt_bridge.health', 'chatgpt_bridge.chat', '1024x1024', '1024x1536', '1536x1024', 'at most eight', 'absolute `out` path')
foreach ($text in $required) { if (-not $staged.Contains($text)) { throw "Missing prompt rule: $text" } }
```

Expected: no output and exit code `0`.

- [ ] **Step 4: Back up and install the staged file**

Create `C:\Users\xun\.codex\AGENTS.md.gpttoimage-YYYYMMDD-HHMMSS.bak`, then copy the validated staged file to `C:\Users\xun\.codex\AGENTS.md` using UTF-8 without altering the staged content.

- [ ] **Step 5: Verify the installed prompt and live MCP service**

Re-run the heading-count, required-text, and original-prefix checks against the installed file. Confirm the installed file hash equals the staged hash. Then run the repository MCP verifier against the already installed bridge and confirm the returned tool names are `chat`, `generate_image`, and `health`.

- [ ] **Step 6: Remove staging files, commit repository documentation, and push**

Delete only `C:\Users\xun\Documents\Codex\2026-07-15\xian-z\work\global-agent-prompt`. Commit the design and plan documents if not already committed, push `main`, and verify remote `main` equals local `HEAD`.
