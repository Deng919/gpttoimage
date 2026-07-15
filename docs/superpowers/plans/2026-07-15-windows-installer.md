# gpttoimage Windows Installer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build and publish a safe, idempotent Windows PowerShell installer that installs `chatgpt-bridge@0.3.0`, registers it as the `chatgpt_bridge` Codex MCP server, verifies the MCP handshake, and can cleanly uninstall only its managed configuration.

**Architecture:** PowerShell entry scripts orchestrate installation, verification, and removal while `scripts/GptToImage.psm1` owns deterministic text transforms and filesystem helpers. Codex configuration is updated through a uniquely marked TOML block with backup-and-rollback semantics. A dependency-free Node.js script performs the real stdio MCP handshake, and a dependency-free PowerShell test runner exercises pure transforms plus isolated end-to-end flows.

**Tech Stack:** Windows PowerShell 5.1+, Node.js 22+, npm, CommonJS-free Node `.mjs`, Codex MCP TOML configuration, Git/GitHub.

---

## File map

- `.gitignore`: excludes dependencies, credentials, logs, backups, temporary files, and generated output.
- `package.json`: repository metadata and stable test/verify npm scripts; it is not the installed bridge package manifest.
- `LICENSE`: MIT license for this wrapper project.
- `SECURITY.md`: authentication, trust-boundary, and vulnerability-reporting guidance.
- `scripts/GptToImage.psm1`: reusable PowerShell functions for path escaping, managed-block transforms, backups, package manifests, process execution, and executable discovery.
- `scripts/verify-mcp.mjs`: dependency-free JSON-RPC/MCP stdio verifier.
- `install.ps1`: preflight, fixed-version npm install, doctor, config transaction, MCP verification, and rollback.
- `verify.ps1`: read-only installation and configuration checks.
- `uninstall.ps1`: managed-block removal and opt-in installed-file deletion.
- `tests/fixtures/fake-mcp.mjs`: deterministic MCP process used to test success and missing-tool paths.
- `tests/run-tests.ps1`: custom test harness and isolated integration tests.
- `README.md`: Chinese-first quick start and project overview.
- `docs/API.md`: callable MCP tool contract and Codex conversation examples.
- `docs/TROUBLESHOOTING.md`: concrete recovery commands for common Windows/Codex failures.
- `examples/prompts.md`: copyable generation and health-check prompts.

### Task 1: Repository safety baseline

**Files:**
- Create: `.gitignore`
- Create: `package.json`
- Create: `LICENSE`
- Create: `SECURITY.md`

- [ ] **Step 1: Add repository exclusions**

Create `.gitignore` with these exact patterns:

```gitignore
node_modules/
outputs/
*.log
*.bak
*.tmp
auth.json
.codex/
.DS_Store
Thumbs.db
```

- [ ] **Step 2: Add repository metadata**

Create `package.json`:

```json
{
  "name": "gpttoimage",
  "version": "1.0.0",
  "private": true,
  "description": "Windows installer that connects chatgpt-bridge to Codex MCP",
  "license": "MIT",
  "scripts": {
    "test": "powershell -NoProfile -ExecutionPolicy Bypass -File ./tests/run-tests.ps1",
    "verify": "powershell -NoProfile -ExecutionPolicy Bypass -File ./verify.ps1"
  },
  "engines": {
    "node": ">=22"
  }
}
```

- [ ] **Step 3: Add license and security policy**

Use the standard MIT text in `LICENSE`, copyright `2026 Deng919`. In `SECURITY.md`, state that the repository never needs OAuth token contents, users must not commit `%USERPROFILE%\.codex\auth.json`, the wrapper is unofficial, and private vulnerability reports should use GitHub Security Advisories for `Deng919/gpttoimage`.

- [ ] **Step 4: Verify and commit**

Run:

```powershell
git diff --check
git status --short
```

Expected: four new files and no whitespace errors.

Commit:

```powershell
git add .gitignore package.json LICENSE SECURITY.md
git commit -m "chore: add repository safety baseline"
```

### Task 2: Managed Codex configuration transforms

**Files:**
- Create: `scripts/GptToImage.psm1`
- Create: `tests/run-tests.ps1`

- [ ] **Step 1: Write failing transform tests**

Create a minimal assertion harness in `tests/run-tests.ps1` with `Assert-Equal`, `Assert-True`, `Assert-Throws`, and `Invoke-Test`. Import `scripts/GptToImage.psm1`, then add tests that call these exact public functions:

```powershell
$block = New-GptToImageManagedBlock -NodePath 'C:\Program Files\nodejs\node.exe' -CliPath 'D:\AI 项目\node_modules\chatgpt-bridge\dist\cli.js'
Assert-True ($block.Contains('command = "C:\\Program Files\\nodejs\\node.exe"')) 'node path must be TOML escaped'
Assert-True ($block.Contains('args = ["D:\\AI 项目\\node_modules\\chatgpt-bridge\\dist\\cli.js", "mcp"]')) 'CLI path must be TOML escaped'

$added = Set-GptToImageManagedBlock -ConfigText "[features]`nnode_repl = true`n" -ManagedBlock $block
Assert-True ($added.Contains('[features]')) 'existing sections must remain'
Assert-Equal 1 ([regex]::Matches($added, [regex]::Escape('# >>> gpttoimage managed block >>>')).Count) 'one managed block expected'

$updated = Set-GptToImageManagedBlock -ConfigText $added -ManagedBlock ($block.Replace('D:\\AI 项目', 'E:\\Bridge'))
Assert-Equal 1 ([regex]::Matches($updated, [regex]::Escape('# >>> gpttoimage managed block >>>')).Count) 'repeat update must be idempotent'
Assert-True ($updated.Contains('E:\\Bridge')) 'new path must replace old path'

$removed = Remove-GptToImageManagedBlock -ConfigText $updated
Assert-True (-not $removed.Contains('gpttoimage managed block')) 'managed block must be removed'
Assert-True ($removed.Contains('[features]')) 'unmanaged config must remain'

Assert-Throws { Set-GptToImageManagedBlock -ConfigText "[mcp_servers.chatgpt_bridge]`ncommand = 'other'`n" -ManagedBlock $block } 'unmanaged same-name section must be rejected'
```

- [ ] **Step 2: Run tests and confirm the missing-module failure**

Run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

Expected: non-zero exit because `scripts/GptToImage.psm1` does not exist.

- [ ] **Step 3: Implement deterministic transforms**

Create `scripts/GptToImage.psm1` with constants for the begin/end markers and implement:

```powershell
function ConvertTo-GptToImageTomlString {
    param([Parameter(Mandatory)][string]$Value)
    return $Value.Replace('\', '\\').Replace('"', '\"').Replace("`r", '\r').Replace("`n", '\n')
}

function New-GptToImageManagedBlock {
    param([Parameter(Mandatory)][string]$NodePath, [Parameter(Mandatory)][string]$CliPath)
    $node = ConvertTo-GptToImageTomlString $NodePath
    $cli = ConvertTo-GptToImageTomlString $CliPath
    return @"
# >>> gpttoimage managed block >>>
[mcp_servers.chatgpt_bridge]
command = "$node"
args = ["$cli", "mcp"]
startup_timeout_sec = 30
tool_timeout_sec = 300
# <<< gpttoimage managed block <<<
"@.Trim()
}

function Set-GptToImageManagedBlock {
    param([AllowEmptyString()][string]$ConfigText, [Parameter(Mandatory)][string]$ManagedBlock)
    $pattern = '(?ms)^# >>> gpttoimage managed block >>>\r?\n.*?^# <<< gpttoimage managed block <<<\r?\n?'
    $matches = [regex]::Matches($ConfigText, $pattern)
    if ($matches.Count -gt 1) { throw 'Codex config contains multiple gpttoimage managed blocks.' }
    $withoutManaged = [regex]::Replace($ConfigText, $pattern, '')
    if ($withoutManaged -match '(?m)^\s*\[mcp_servers\.chatgpt_bridge\]\s*$') {
        throw 'Codex config contains an unmanaged [mcp_servers.chatgpt_bridge] section.'
    }
    $base = $withoutManaged.TrimEnd("`r", "`n")
    if ($base.Length -eq 0) { return "$ManagedBlock`n" }
    return "$base`n`n$ManagedBlock`n"
}

function Remove-GptToImageManagedBlock {
    param([AllowEmptyString()][string]$ConfigText)
    $pattern = '(?ms)^# >>> gpttoimage managed block >>>\r?\n.*?^# <<< gpttoimage managed block <<<\r?\n?'
    $matches = [regex]::Matches($ConfigText, $pattern)
    if ($matches.Count -gt 1) { throw 'Codex config contains multiple gpttoimage managed blocks.' }
    return ([regex]::Replace($ConfigText, $pattern, '')).TrimEnd("`r", "`n") + "`n"
}
```

Export only the public functions explicitly with `Export-ModuleMember`.

- [ ] **Step 4: Run tests and commit**

Run the test command from Step 2. Expected: all transform tests pass and exit code is zero.

Commit:

```powershell
git add scripts/GptToImage.psm1 tests/run-tests.ps1
git commit -m "feat: add safe Codex config transforms"
```

### Task 3: Filesystem and process helpers

**Files:**
- Modify: `scripts/GptToImage.psm1`
- Modify: `tests/run-tests.ps1`

- [ ] **Step 1: Add failing helper tests**

Add isolated tests for:

```powershell
$manifest = New-GptToImageBridgeManifest -Version '0.3.0'
$parsed = $manifest | ConvertFrom-Json
Assert-Equal '0.3.0' $parsed.dependencies.'chatgpt-bridge' 'bridge version must be exact'

$root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $root | Out-Null
$config = Join-Path $root 'config.toml'
Write-GptToImageUtf8NoBom -Path $config -Content "中文`n"
$bytes = [IO.File]::ReadAllBytes($config)
Assert-True (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191)) 'config must not contain UTF-8 BOM'
$backup = Backup-GptToImageFile -Path $config
Assert-True (Test-Path -LiteralPath $backup) 'backup must exist'
```

- [ ] **Step 2: Run and confirm missing-function failures**

Run the full test suite. Expected: failures naming `New-GptToImageBridgeManifest`, `Write-GptToImageUtf8NoBom`, or `Backup-GptToImageFile`.

- [ ] **Step 3: Implement helpers**

Add:

```powershell
function New-GptToImageBridgeManifest {
    param([Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$')][string]$Version)
    $value = [ordered]@{
        name = 'gpttoimage-runtime'
        private = $true
        dependencies = [ordered]@{ 'chatgpt-bridge' = $Version }
    }
    return $value | ConvertTo-Json -Depth 4
}

function Write-GptToImageUtf8NoBom {
    param([Parameter(Mandatory)][string]$Path, [AllowEmptyString()][string]$Content)
    $parent = Split-Path -Parent $Path
    if ($parent) { [IO.Directory]::CreateDirectory($parent) | Out-Null }
    [IO.File]::WriteAllText($Path, $Content, [Text.UTF8Encoding]::new($false))
}

function Backup-GptToImageFile {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
    $backup = "$Path.gpttoimage-$stamp.bak"
    Copy-Item -LiteralPath $Path -Destination $backup -ErrorAction Stop
    return $backup
}

function Resolve-GptToImageExecutable {
    param([Parameter(Mandatory)][string]$Name)
    $command = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $command) { throw "Required executable not found: $Name" }
    return $command.Source
}

function Invoke-GptToImageProcess {
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$ArgumentList = @(), [string]$WorkingDirectory)
    $previous = $LASTEXITCODE
    if ($WorkingDirectory) { Push-Location $WorkingDirectory }
    try { & $FilePath @ArgumentList; $code = $LASTEXITCODE }
    finally { if ($WorkingDirectory) { Pop-Location }; $global:LASTEXITCODE = $previous }
    if ($code -ne 0) { throw "Process failed with exit code $code: $FilePath $($ArgumentList -join ' ')" }
}
```

Export the new public functions.

- [ ] **Step 4: Run tests and commit**

Expected: all helper and transform tests pass.

```powershell
git add scripts/GptToImage.psm1 tests/run-tests.ps1
git commit -m "feat: add installer filesystem helpers"
```

### Task 4: MCP handshake verifier

**Files:**
- Create: `scripts/verify-mcp.mjs`
- Create: `tests/fixtures/fake-mcp.mjs`
- Modify: `tests/run-tests.ps1`

- [ ] **Step 1: Add a deterministic fake MCP server**

Implement `tests/fixtures/fake-mcp.mjs` as a line-oriented JSON-RPC process. It must answer `initialize` with protocol version `2025-03-26`, answer `tools/list` with `generate_image`, `chat`, and `health`, and omit `health` when launched with `--missing-tool`.

- [ ] **Step 2: Add failing verifier tests**

Add tests that launch:

```powershell
$node = (Get-Command node).Source
$verifier = Join-Path $repoRoot 'scripts\verify-mcp.mjs'
$fake = Join-Path $repoRoot 'tests\fixtures\fake-mcp.mjs'
& $node $verifier --node $node --cli $fake --timeout 5000
Assert-Equal 0 $LASTEXITCODE 'valid MCP server must verify'
& $node $verifier --node $node --cli $fake --timeout 5000 --server-arg=--missing-tool
Assert-True ($LASTEXITCODE -ne 0) 'missing required tool must fail'
```

Run tests. Expected: verifier launch fails because `scripts/verify-mcp.mjs` is absent.

- [ ] **Step 3: Implement verifier**

The verifier must:

1. Parse `--node`, `--cli`, `--timeout`, and repeated `--server-arg=` values without dependencies.
2. Spawn `node <cli> <server args>` with piped stdin/stdout/stderr and no shell.
3. Send newline-delimited JSON-RPC requests with monotonically increasing numeric IDs.
4. Ignore non-JSON stdout lines and notifications.
5. Resolve pending calls by response ID.
6. Fail on timeout, early process exit, JSON-RPC error, or absent required tool.
7. Kill the child in `finally` and print one JSON summary on success:

```json
{"ok":true,"tools":["chat","generate_image","health"]}
```

- [ ] **Step 4: Run focused and full tests**

Run:

```powershell
node .\scripts\verify-mcp.mjs --node (Get-Command node).Source --cli .\tests\fixtures\fake-mcp.mjs --timeout 5000
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
```

Expected: first command prints `"ok":true`; full suite passes both success and missing-tool cases.

- [ ] **Step 5: Commit**

```powershell
git add scripts/verify-mcp.mjs tests/fixtures/fake-mcp.mjs tests/run-tests.ps1
git commit -m "feat: add MCP handshake verifier"
```

### Task 5: One-click installer with rollback

**Files:**
- Create: `install.ps1`
- Modify: `tests/run-tests.ps1`

- [ ] **Step 1: Add isolated installer tests**

Create a temporary `CodexHome`, install directory, fake `node.exe`/`npm.cmd` shims, and fake bridge CLI. Tests must assert:

- `-WhatIf` creates neither config nor install files.
- normal install creates a fixed bridge manifest and one managed block.
- a second install keeps exactly one block.
- an unmanaged `[mcp_servers.chatgpt_bridge]` causes non-zero exit and leaves bytes unchanged.
- forced MCP verification failure restores the original config bytes.

Invoke the installer in a child PowerShell process so termination and exit codes match real usage:

```powershell
& powershell -NoProfile -ExecutionPolicy Bypass -File $installer -InstallDir $installDir -CodexHome $codexHome -NodePath $fakeNode -NpmPath $fakeNpm -SkipDoctor
Assert-Equal 0 $LASTEXITCODE 'isolated install must succeed'
```

`-NodePath` and `-NpmPath` are testability overrides; document them as advanced parameters.

- [ ] **Step 2: Run tests and confirm installer absence failure**

Run full tests. Expected: isolated installer test fails because `install.ps1` is absent.

- [ ] **Step 3: Implement installer transaction**

Create `install.ps1` with:

```powershell
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'gpttoimage\chatgpt-bridge'),
    [string]$CodexHome = (Join-Path $env:USERPROFILE '.codex'),
    [ValidatePattern('^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$')][string]$BridgeVersion = '0.3.0',
    [switch]$SkipDoctor,
    [string]$NodePath,
    [string]$NpmPath
)
$ErrorActionPreference = 'Stop'
```

Then execute this exact order:

1. Import the module relative to `$PSScriptRoot`.
2. Resolve absolute install and Codex paths and reject an empty/root install target.
3. Resolve `node.exe` and `npm.cmd` unless explicit overrides are supplied.
4. Require Node major version 22 or newer, matching `chatgpt-bridge@0.3.0` package metadata.
5. Require `$CodexHome\auth.json` unless `-SkipDoctor` is set; never read its content.
6. Return before writes when `$WhatIfPreference` is true, while printing exact target paths.
7. Create the install directory and write its runtime `package.json` with UTF-8 no BOM.
8. Run `npm install --save-exact --ignore-scripts=false` in the install directory.
9. Confirm `node_modules\chatgpt-bridge\dist\cli.js` exists.
10. Unless skipped, run `node <cli> doctor`.
11. Read config as UTF-8 or use an empty string, construct and validate the new config text in memory.
12. Back up existing config, write new content to a same-directory `.tmp`, then atomically move it over `config.toml`.
13. Run `node scripts\verify-mcp.mjs --node <node> --cli <cli> --timeout 30000 --server-arg=mcp`.
14. On any post-config failure, restore the backup; if no prior file existed, delete only the newly created config.
15. Print installed version, config path, backup path, and `Restart Codex before using chatgpt_bridge.`

- [ ] **Step 4: Run install tests and commit**

Run full tests twice. Expected: both runs pass, proving no test depends on leftover state.

```powershell
git add install.ps1 tests/run-tests.ps1
git commit -m "feat: add transactional Windows installer"
```

### Task 6: Read-only verification and safe uninstall

**Files:**
- Create: `verify.ps1`
- Create: `uninstall.ps1`
- Modify: `tests/run-tests.ps1`

- [ ] **Step 1: Add failing verify/uninstall tests**

Using a temp config containing unrelated sections plus the managed block, assert:

- `verify.ps1 -SkipDoctor` returns zero for correct paths and tools.
- verification returns non-zero for two marker blocks or a missing CLI.
- default uninstall removes only the managed block and retains install files.
- `-RemoveFiles` deletes the exact normalized install directory.
- uninstall is idempotent when the marker block is already absent.

- [ ] **Step 2: Implement `verify.ps1`**

Accept `-InstallDir`, `-CodexHome`, `-SkipDoctor`, and advanced `-NodePath`. Check runtime manifest version, bridge CLI, exactly one begin/end marker, and matching paths in the generated expected block. Unless skipped, run doctor. Always run the MCP verifier. Print a concise table and exit non-zero when any check fails; do not mutate files.

- [ ] **Step 3: Implement `uninstall.ps1`**

Use:

```powershell
[CmdletBinding(SupportsShouldProcess, ConfirmImpact='High')]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'gpttoimage\chatgpt-bridge'),
    [string]$CodexHome = (Join-Path $env:USERPROFILE '.codex'),
    [switch]$RemoveFiles
)
```

Read the config, call `Remove-GptToImageManagedBlock`, and write only when text changed. Back up before the write. If `-RemoveFiles` is present, normalize the target, reject drive roots and paths outside a directory named `gpttoimage` unless the user supplied the path explicitly, then use `ShouldProcess` before `Remove-Item -LiteralPath ... -Recurse -Force`. Print every changed path.

- [ ] **Step 4: Run tests and commit**

Expected: full suite passes twice with no changes outside test temp directories.

```powershell
git add verify.ps1 uninstall.ps1 tests/run-tests.ps1
git commit -m "feat: add verification and safe uninstall"
```

### Task 7: User and API documentation

**Files:**
- Create: `README.md`
- Create: `docs/API.md`
- Create: `docs/TROUBLESHOOTING.md`
- Create: `examples/prompts.md`

- [ ] **Step 1: Write Chinese-first README**

Include these executable commands with the final raw GitHub URL:

```powershell
git clone https://github.com/Deng919/gpttoimage.git
cd gpttoimage
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\verify.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1
```

State prerequisites: Windows PowerShell 5.1+, Node 22+, npm, Codex OAuth login, ChatGPT access. Explain the restart requirement, default paths, exact dependency version, upstream ownership, personal-use risk, and that no API key is required by this wrapper.

- [ ] **Step 2: Write the MCP API reference**

Document `generate_image`, `chat`, and `health` using the tool schemas returned by the installed `chatgpt-bridge@0.3.0`. For every parameter include name, type, required status, default/constraints, and one Codex natural-language example. Explain that generated files are returned by the bridge and that reference-image paths must be accessible locally.

- [ ] **Step 3: Write troubleshooting and prompt examples**

Give concrete diagnostic commands for `node --version`, `npm --version`, `chatgpt-bridge doctor`, `verify.ps1`, config backup restoration, OAuth re-login, Codex restart, rate limits, Chinese/space paths, and PowerShell execution-policy invocation. Add copyable prompts for square, 16:9, 9:16, transparent-background, image edit, and health checks.

- [ ] **Step 4: Validate documentation and commit**

Run:

```powershell
$blocked = @('T' + 'BD', 'T' + 'ODO', 'FIX' + 'ME', '待' + '定', '占' + '位')
$hits = Get-ChildItem README.md,docs,examples -Recurse -File | Select-String -Pattern $blocked
if ($hits) { $hits; exit 1 }
rg -n "auth\.json|node_modules|generate_image|chat|health" README.md docs examples
git diff --check
```

Expected: the placeholder scan has no matches; the second scan finds explanatory references only and no token contents.

```powershell
git add README.md docs/API.md docs/TROUBLESHOOTING.md examples/prompts.md
git commit -m "docs: add setup and MCP API guides"
```

### Task 8: Full verification and publication

**Files:**
- Modify only files revealed defective by verification.

- [ ] **Step 1: Run static and test checks**

```powershell
git diff --check
powershell -NoProfile -ExecutionPolicy Bypass -Command "$errors=$null; [void][Management.Automation.Language.Parser]::ParseFile((Resolve-Path '.\install.ps1'),[ref]$null,[ref]$errors); if($errors){$errors; exit 1}"
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
npm test
```

Expected: all commands exit zero.

- [ ] **Step 2: Run isolated end-to-end lifecycle**

Use a newly created temp root and fixture executables, then run install, repeat install, verify, uninstall, and verify absence. Assert the real `%USERPROFILE%\.codex\config.toml` timestamp and SHA-256 remain unchanged.

- [ ] **Step 3: Audit public content**

```powershell
git status --short
git ls-files
git grep -n -E "(access[_-]?t[o]ken|refresh[_-]?t[o]ken|Authorization:[ ]B[e]arer|s[k]-[A-Za-z0-9])"
git log --oneline --decorate -10
```

Expected: no dependency folders, auth files, generated images, or credential-like strings; working tree clean after any required fix commit.

- [ ] **Step 4: Push main and verify remote**

```powershell
git branch -M main
git push -u origin main
git ls-remote --heads origin main
```

Expected: push succeeds and remote `refs/heads/main` resolves to the same commit as local `HEAD`.

- [ ] **Step 5: Record handoff**

Report the GitHub URL, final commit SHA, test count, exact local repository path, and any limitation discovered during a real doctor check. Do not claim a live OAuth test unless it was actually run against the user's existing authenticated installation.
