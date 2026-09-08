$ErrorActionPreference = 'Stop'

$script:Passed = 0
$script:Failed = 0

function Assert-Equal {
    param(
        [Parameter(Mandatory, Position = 0)]$Expected,
        [Parameter(Mandatory, Position = 1)]$Actual,
        [Parameter(Mandatory, Position = 2)][string]$Message
    )

    if ($Expected -cne $Actual) {
        throw "$Message`nExpected: <$Expected>`nActual:   <$Actual>"
    }
}

function Assert-True {
    param(
        [Parameter(Mandatory, Position = 0)][bool]$Condition,
        [Parameter(Mandatory, Position = 1)][string]$Message
    )

    if (-not $Condition) {
        throw $Message
    }
}

function Assert-Throws {
    param(
        [Parameter(Mandatory, Position = 0)][scriptblock]$Action,
        [Parameter(Mandatory, Position = 1)][string]$Message
    )

    $threw = $false
    try {
        & $Action
    }
    catch {
        $threw = $true
    }

    if (-not $threw) {
        throw $Message
    }
}

function Get-TestFileHash {
    param([Parameter(Mandatory)][string]$Path)

    $stream = [IO.File]::OpenRead($Path)
    $sha256 = [Security.Cryptography.SHA256]::Create()
    try {
        return [BitConverter]::ToString($sha256.ComputeHash($stream)).Replace('-', '')
    }
    finally {
        $sha256.Dispose()
        $stream.Dispose()
    }
}

function Invoke-Test {
    param(
        [Parameter(Mandatory, Position = 0)][string]$Name,
        [Parameter(Mandatory, Position = 1)][scriptblock]$Test
    )

    try {
        & $Test
        $script:Passed++
        Write-Host "PASS: $Name"
    }
    catch {
        $script:Failed++
        Write-Host "FAIL: $Name"
        Write-Host "  $($_.Exception.Message)"
    }
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $repoRoot 'scripts\GptToImage.psm1'

try {
    Import-Module $modulePath -Force -ErrorAction Stop
}
catch {
    Write-Host 'FAIL: import scripts/GptToImage.psm1'
    Write-Host "  $($_.Exception.Message)"
    Write-Host 'Summary: 0 passed, 1 failed'
    exit 1
}

$beginMarker = '# >>> gpttoimage managed block >>>'
$endMarker = '# <<< gpttoimage managed block <<<'

Invoke-Test 'New managed block is exact and TOML-escapes Windows paths' {
    $block = New-GptToImageManagedBlock `
        -NodePath 'C:\Program Files\nodejs\node.exe' `
        -ProxyPath 'D:\AI 项目\gpttoimage-mcp-proxy.mjs' `
        -CliPath 'D:\AI 项目\node_modules\chatgpt-bridge\dist\cli.js'
    $intendedChinese = ([string][char]0x9879) + ([string][char]0x76EE)

    $expected = @'
# >>> gpttoimage managed block >>>
[mcp_servers.chatgpt_bridge]
command = "C:\\Program Files\\nodejs\\node.exe"
args = ["D:\\AI 项目\\gpttoimage-mcp-proxy.mjs", "--cli", "D:\\AI 项目\\node_modules\\chatgpt-bridge\\dist\\cli.js"]
startup_timeout_sec = 30
tool_timeout_sec = 300
# <<< gpttoimage managed block <<<
'@.Trim().Replace("`r`n", "`n").Replace("`r", "`n")

    Assert-Equal $expected $block 'managed block text must match exactly'
    Assert-True ($block.Contains($intendedChinese)) 'parsed path must contain U+9879 U+76EE'
    Assert-Equal 1 ([regex]::Matches($block, [regex]::Escape($beginMarker)).Count) 'one begin marker expected'
    Assert-Equal 1 ([regex]::Matches($block, [regex]::Escape($endMarker)).Count) 'one end marker expected'
}

Invoke-Test 'New managed block escapes a double quote in a Chinese path' {
    $block = New-GptToImageManagedBlock `
        -NodePath 'C:\Program Files\node"special\node.exe' `
        -ProxyPath 'D:\AI 项目\gpttoimage-mcp-proxy.mjs' `
        -CliPath 'D:\AI 项目\chatgpt-bridge\cli.js'

    Assert-True ($block.Contains('command = "C:\\Program Files\\node\"special\\node.exe"')) 'double quotes and backslashes must be TOML escaped'
    Assert-True ($block.Contains('D:\\AI 项目\\chatgpt-bridge\\cli.js')) 'Chinese path text must be preserved'
}

Invoke-Test 'New managed block TOML-escapes all prohibited control characters' {
    $nodePath = 'C:\prefix' +
        ([char]0x08) + ([char]0x09) + ([char]0x0A) + ([char]0x0C) + ([char]0x0D) +
        ([char]0x00) + ([char]0x01) + ([char]0x0B) + ([char]0x1F) + ([char]0x7F) +
        '"\node.exe'
    $block = New-GptToImageManagedBlock -NodePath $nodePath -ProxyPath 'D:\bridge\gpttoimage-mcp-proxy.mjs' -CliPath 'D:\bridge\cli.js'
    $commandLine = $block -split "`n" | Where-Object { $_ -like 'command = *' }

    Assert-Equal 'command = "C:\\prefix\b\t\n\f\r\u0000\u0001\u000B\u001F\u007F\"\\node.exe"' $commandLine 'TOML basic strings must escape short and Unicode control characters'
}

Invoke-Test 'Set adds exactly one managed block to empty config' {
    $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -ProxyPath 'D:\bridge\gpttoimage-mcp-proxy.mjs' -CliPath 'D:\bridge\cli.js'
    $actual = Set-GptToImageManagedBlock -ConfigText '' -ManagedBlock $block

    Assert-Equal "$block`n" $actual 'empty config must contain only the managed block and one final LF'
    Assert-Equal 1 ([regex]::Matches($actual, [regex]::Escape($beginMarker)).Count) 'one managed block expected'
}

Invoke-Test 'Set preserves unrelated nonempty config' {
    $config = "[features]`nnode_repl = true`n`n[mcp_servers.anysearch]`ncommand = 'search'`n"
    $block = New-GptToImageManagedBlock -NodePath 'C:\Program Files\nodejs\node.exe' -ProxyPath 'D:\AI 项目\gpttoimage-mcp-proxy.mjs' -CliPath 'D:\AI 项目\bridge\cli.js'
    $actual = Set-GptToImageManagedBlock -ConfigText $config -ManagedBlock $block

    Assert-True ($actual.Contains("[features]`nnode_repl = true")) 'features section must remain'
    Assert-True ($actual.Contains("[mcp_servers.anysearch]`ncommand = 'search'")) 'other MCP sections must remain'
    Assert-Equal 1 ([regex]::Matches($actual, [regex]::Escape($beginMarker)).Count) 'one managed block expected'
}

Invoke-Test 'Set replaces an existing managed block idempotently' {
    $oldBlock = New-GptToImageManagedBlock -NodePath 'C:\Program Files\nodejs\node.exe' -ProxyPath 'D:\Old 项目\gpttoimage-mcp-proxy.mjs' -CliPath 'D:\Old 项目\bridge\cli.js'
    $newBlock = New-GptToImageManagedBlock -NodePath 'C:\Program Files\nodejs\node.exe' -ProxyPath 'E:\New 项目\gpttoimage-mcp-proxy.mjs' -CliPath 'E:\New 项目\bridge\cli.js'
    $initial = Set-GptToImageManagedBlock -ConfigText "[features]`nnode_repl = true`n" -ManagedBlock $oldBlock
    $updated = Set-GptToImageManagedBlock -ConfigText $initial -ManagedBlock $newBlock
    $reapplied = Set-GptToImageManagedBlock -ConfigText $updated -ManagedBlock $newBlock

    Assert-Equal $updated $reapplied 'reapplying the same block must be deterministic'
    Assert-Equal 1 ([regex]::Matches($updated, [regex]::Escape($beginMarker)).Count) 'repeat update must retain one block'
    Assert-True ($updated.Contains('E:\\New 项目')) 'new install path must appear'
    Assert-True (-not $updated.Contains('D:\\Old 项目')) 'old install path must be absent'
}

Invoke-Test 'Remove deletes only the managed block' {
    $config = "[features]`nnode_repl = true`n`n[mcp_servers.anysearch]`ncommand = 'search'`n"
    $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -ProxyPath 'D:\bridge\gpttoimage-mcp-proxy.mjs' -CliPath 'D:\bridge\cli.js'
    $withBlock = Set-GptToImageManagedBlock -ConfigText $config -ManagedBlock $block
    $removed = Remove-GptToImageManagedBlock -ConfigText $withBlock

    Assert-True (-not $removed.Contains('gpttoimage managed block')) 'managed markers must be removed'
    Assert-True ($removed.Contains('[features]')) 'features section must remain'
    Assert-True ($removed.Contains('[mcp_servers.anysearch]')) 'other MCP section must remain'
    Assert-True ($removed.EndsWith("`n")) 'result must end in LF'
    Assert-True (-not $removed.EndsWith("`n`n")) 'result must end in exactly one LF'
}

Invoke-Test 'Set rejects an unmanaged same-name section outside a valid block' {
    $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -ProxyPath 'D:\bridge\gpttoimage-mcp-proxy.mjs' -CliPath 'D:\bridge\cli.js'
    $config = "$block`n`n[features]`nnode_repl = true`n`n[mcp_servers.chatgpt_bridge]`ncommand = 'other'`n"

    Assert-Throws {
        Set-GptToImageManagedBlock -ConfigText $config -ManagedBlock $block
    } 'unmanaged same-name section must be rejected even when a managed block exists'
}

Invoke-Test 'Set rejects commented unmanaged table headers with surrounding whitespace' {
    $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -ProxyPath 'D:\bridge\gpttoimage-mcp-proxy.mjs' -CliPath 'D:\bridge\cli.js'

    Assert-Throws {
        Set-GptToImageManagedBlock -ConfigText "[mcp_servers.chatgpt_bridge] # user-owned`ncommand = 'other'`n" -ManagedBlock $block
    } 'trailing TOML comments must not hide an unmanaged same-name section'
    Assert-Throws {
        Set-GptToImageManagedBlock -ConfigText " `t[mcp_servers.chatgpt_bridge] `t # user-owned`ncommand = 'other'`n" -ManagedBlock $block
    } 'surrounding spaces and tabs must not hide an unmanaged same-name section'
}

Invoke-Test 'Set and Remove reject multiple managed blocks' {
    $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -ProxyPath 'D:\bridge\gpttoimage-mcp-proxy.mjs' -CliPath 'D:\bridge\cli.js'
    $config = "$block`n`n[features]`nnode_repl = true`n`n$block`n"

    Assert-Throws {
        Set-GptToImageManagedBlock -ConfigText $config -ManagedBlock $block
    } 'Set must reject multiple managed blocks'
    Assert-Throws {
        Remove-GptToImageManagedBlock -ConfigText $config
    } 'Remove must reject multiple managed blocks'
}

Invoke-Test 'Set normalizes CRLF and LF deterministically' {
    $block = New-GptToImageManagedBlock -NodePath 'C:\Program Files\nodejs\node.exe' -ProxyPath 'D:\AI 项目\gpttoimage-mcp-proxy.mjs' -CliPath 'D:\AI 项目\bridge\cli.js'
    $lf = "[features]`nnode_repl = true`n"
    $crlf = $lf.Replace("`n", "`r`n")
    $fromLf = Set-GptToImageManagedBlock -ConfigText $lf -ManagedBlock $block
    $fromCrlf = Set-GptToImageManagedBlock -ConfigText $crlf -ManagedBlock $block.Replace("`n", "`r`n")

    Assert-Equal $fromLf $fromCrlf 'CRLF and LF input must produce identical output'
    Assert-True (-not $fromCrlf.Contains("`r")) 'output must use LF only'
    Assert-True ($fromCrlf.EndsWith("`n")) 'output must end in LF'
    Assert-True (-not $fromCrlf.EndsWith("`n`n")) 'output must end in exactly one LF'
}

Invoke-Test 'Remove normalizes CRLF and ends in exactly one LF' {
    $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -ProxyPath 'D:\bridge\gpttoimage-mcp-proxy.mjs' -CliPath 'D:\bridge\cli.js'
    $lf = "[features]`nnode_repl = true`n`n$block`n"
    $crlf = $lf.Replace("`n", "`r`n")
    $removed = Remove-GptToImageManagedBlock -ConfigText $crlf

    Assert-Equal "[features]`nnode_repl = true`n" $removed 'Remove must preserve adjacent config and normalize line endings'
}

Invoke-Test 'Set and Remove reject malformed marker pairs' {
    $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -ProxyPath 'D:\bridge\gpttoimage-mcp-proxy.mjs' -CliPath 'D:\bridge\cli.js'
    $missingEnd = "$beginMarker`n[mcp_servers.chatgpt_bridge]`ncommand = 'broken'`n"
    $loneEnd = "[features]`nnode_repl = true`n$endMarker`n"

    Assert-Throws {
        Set-GptToImageManagedBlock -ConfigText $missingEnd -ManagedBlock $block
    } 'Set must reject a missing end marker'
    Assert-Throws {
        Remove-GptToImageManagedBlock -ConfigText $missingEnd
    } 'Remove must reject a missing end marker'
    Assert-Throws {
        Set-GptToImageManagedBlock -ConfigText $loneEnd -ManagedBlock $block
    } 'Set must reject a lone end marker'
    Assert-Throws {
        Remove-GptToImageManagedBlock -ConfigText $loneEnd
    } 'Remove must reject a lone end marker'
}

Invoke-Test 'Bridge manifest pins an exact validated version' {
    $manifest = New-GptToImageBridgeManifest -Version '0.3.0'
    $parsed = $manifest | ConvertFrom-Json

    Assert-Equal 'gpttoimage-runtime' $parsed.name 'runtime package name must be stable'
    Assert-True ([bool]$parsed.private) 'runtime package must be private'
    Assert-Equal '0.3.0' $parsed.dependencies.'chatgpt-bridge' 'bridge version must be exact'
    Assert-Throws {
        New-GptToImageBridgeManifest -Version 'latest'
    } 'floating versions must be rejected'
}

Invoke-Test 'UTF-8 writer omits BOM and backup preserves bytes' {
    $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-' + [guid]::NewGuid())
    try {
        $config = Join-Path $root 'nested\config.toml'
        Write-GptToImageUtf8NoBom -Path $config -Content "中文配置`n"
        $bytes = [IO.File]::ReadAllBytes($config)
        Assert-True ($bytes.Length -gt 3) 'UTF-8 file must contain data'
        Assert-True (-not ($bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191)) 'UTF-8 file must not contain BOM'
        Assert-Equal "中文配置`n" ([IO.File]::ReadAllText($config, [Text.Encoding]::UTF8)) 'written content must round-trip'

        $backup = Backup-GptToImageFile -Path $config
        Assert-True (Test-Path -LiteralPath $backup -PathType Leaf) 'backup must exist'
        Assert-Equal ([Convert]::ToBase64String($bytes)) ([Convert]::ToBase64String([IO.File]::ReadAllBytes($backup))) 'backup bytes must match source'
        Assert-True ($backup -match '\.gpttoimage-\d{8}-\d{6}-\d{3}\.bak$') 'backup name must contain a sortable timestamp'
    }
    finally {
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    }
}

Invoke-Test 'Executable resolution and process invocation are controlled' {
    $powershellPath = Resolve-GptToImageExecutable -Name 'powershell.exe'
    Assert-True (Test-Path -LiteralPath $powershellPath -PathType Leaf) 'resolved executable must exist'
    Assert-Throws {
        Resolve-GptToImageExecutable -Name 'gpttoimage-command-that-does-not-exist.exe'
    } 'missing executable must throw'

    $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-process-' + [guid]::NewGuid())
    try {
        New-Item -ItemType Directory -Path $root | Out-Null
        $actualDirectory = (Invoke-GptToImageProcess -FilePath $env:ComSpec -ArgumentList @('/d', '/c', 'cd') -WorkingDirectory $root | Out-String).Trim()
        Assert-Equal ([IO.Path]::GetFullPath($root).TrimEnd('\')) ([IO.Path]::GetFullPath($actualDirectory).TrimEnd('\')) 'process must run in requested directory'
        Assert-Throws {
            Invoke-GptToImageProcess -FilePath $env:ComSpec -ArgumentList @('/d', '/c', 'exit 7')
        } 'nonzero process exit must throw'
    }
    finally {
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    }
}

Invoke-Test 'MCP verifier accepts exactly the required tools' {
    $node = Resolve-GptToImageExecutable -Name 'node.exe'
    $verifier = Join-Path $repoRoot 'scripts\verify-mcp.mjs'
    $fake = Join-Path $repoRoot 'tests\fixtures\fake-mcp.mjs'

    $output = & $node $verifier --node $node --cli $fake --timeout 5000 2>&1 | Out-String
    Assert-Equal 0 $LASTEXITCODE 'valid MCP server must verify'
    Assert-True ($output.Contains('"ok":true')) 'success output must be machine-readable JSON'
    Assert-True ($output.Contains('"generate_image"')) 'success output must list generate_image'
    Assert-True ($output.Contains('"chat"')) 'success output must list chat'
    Assert-True ($output.Contains('"health"')) 'success output must list health'
}

Invoke-Test 'MCP verifier rejects missing tools, timeout, and early exit' {
    $node = Resolve-GptToImageExecutable -Name 'node.exe'
    $verifier = Join-Path $repoRoot 'scripts\verify-mcp.mjs'
    $fake = Join-Path $repoRoot 'tests\fixtures\fake-mcp.mjs'
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $missingOutput = & $node $verifier --node $node --cli $fake --timeout 5000 --server-arg=--missing-tool 2>&1 | Out-String
        Assert-True ($LASTEXITCODE -ne 0) 'missing required tool must fail'
        Assert-True ($missingOutput.Contains('health')) 'missing-tool error must identify health'

        $timeoutOutput = & $node $verifier --node $node --cli $fake --timeout 100 --server-arg=--hang 2>&1 | Out-String
        Assert-True ($LASTEXITCODE -ne 0) 'unresponsive MCP server must time out'
        Assert-True ($timeoutOutput -match '(?i)timed out|timeout') 'timeout error must be actionable'

        $exitOutput = & $node $verifier --node $node --cli $fake --timeout 5000 --server-arg=--exit-early 2>&1 | Out-String
        Assert-True ($LASTEXITCODE -ne 0) 'early MCP process exit must fail'
        Assert-True ($exitOutput -match '(?i)exit') 'early-exit error must be actionable'
    }
    finally {
        $ErrorActionPreference = $previousPreference
    }
}

Invoke-Test 'Installer WhatIf performs no writes' {
    $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-install-whatif-' + [guid]::NewGuid())
    try {
        $installDir = Join-Path $root 'AI 项目\runtime'
        $codexHome = Join-Path $root 'codex home'
        $fakeNpm = Join-Path $root 'fake-npm.cmd'
        [IO.Directory]::CreateDirectory($root) | Out-Null
        [IO.File]::WriteAllText($fakeNpm, "@echo off`r`nexit /b 0`r`n", [Text.Encoding]::ASCII)
        $node = Resolve-GptToImageExecutable -Name 'node.exe'
        $installer = Join-Path $repoRoot 'install.ps1'

        $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $installer -InstallDir $installDir -CodexHome $codexHome -NodePath $node -NpmPath $fakeNpm -SkipDoctor -WhatIf 2>&1 | Out-String
        Assert-Equal 0 $LASTEXITCODE 'WhatIf must succeed'
        Assert-True (-not (Test-Path -LiteralPath $installDir)) 'WhatIf must not create install directory'
        Assert-True (-not (Test-Path -LiteralPath $codexHome)) 'WhatIf must not create Codex directory'
        Assert-True ($output.Contains($installDir)) 'WhatIf output must name install target'
        Assert-True ($output.Contains((Join-Path $codexHome 'config.toml'))) 'WhatIf output must name config target'
    }
    finally {
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    }
}

Invoke-Test 'Installer and repository require the upstream Node 22 baseline' {
    $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-node-version-' + [guid]::NewGuid())
    try {
        $repositoryManifest = [IO.File]::ReadAllText((Join-Path $repoRoot 'package.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
        Assert-Equal '>=22' $repositoryManifest.engines.node 'repository metadata must match chatgpt-bridge engine requirement'

        [IO.Directory]::CreateDirectory($root) | Out-Null
        $legacyNode = Join-Path $root 'node20.cmd'
        $fakeNpm = Join-Path $root 'npm.cmd'
        [IO.File]::WriteAllText($legacyNode, "@echo off`r`necho v20.19.0`r`nexit /b 0`r`n", [Text.Encoding]::ASCII)
        [IO.File]::WriteAllText($fakeNpm, "@echo off`r`nexit /b 0`r`n", [Text.Encoding]::ASCII)
        $installer = Join-Path $repoRoot 'install.ps1'
        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $installer -InstallDir (Join-Path $root 'runtime') -CodexHome (Join-Path $root 'codex') -NodePath $legacyNode -NpmPath $fakeNpm -SkipDoctor -WhatIf 2>&1 | Out-String
        $exitCode = $LASTEXITCODE
        $ErrorActionPreference = $previousPreference

        Assert-True ($exitCode -ne 0) 'Node 20 must be rejected before installation'
        Assert-True ($output.Contains('22')) 'Node version error must name the minimum supported major version'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'runtime'))) 'version rejection must not create install files'
    }
    finally {
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    }
}

Invoke-Test 'Installer is idempotent and preserves unrelated Codex config' {
    $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-install-ok-' + [guid]::NewGuid())
    $oldFakeCli = $env:GPTTOIMAGE_TEST_FAKE_CLI
    $oldMode = $env:GPTTOIMAGE_FAKE_MCP_MODE
    try {
        $installDir = Join-Path $root 'AI 项目\runtime'
        $codexHome = Join-Path $root 'codex home'
        $fakeNpm = Join-Path $root 'fake-npm.cmd'
        $configPath = Join-Path $codexHome 'config.toml'
        [IO.Directory]::CreateDirectory($codexHome) | Out-Null
        [IO.File]::WriteAllText($configPath, "[features]`nnode_repl = true`n", (New-Object Text.UTF8Encoding($false)))
        $fakeNpmBody = @'
@echo off
mkdir "node_modules\chatgpt-bridge\dist" 2>nul
copy /y "%GPTTOIMAGE_TEST_FAKE_CLI%" "node_modules\chatgpt-bridge\dist\cli.js" >nul
if errorlevel 1 exit /b 8
echo {"lockfileVersion":3} > package-lock.json
exit /b 0
'@
        [IO.File]::WriteAllText($fakeNpm, $fakeNpmBody.Replace("`n", "`r`n"), [Text.Encoding]::ASCII)
        $env:GPTTOIMAGE_TEST_FAKE_CLI = Join-Path $repoRoot 'tests\fixtures\fake-mcp.mjs'
        $env:GPTTOIMAGE_FAKE_MCP_MODE = ''
        $node = Resolve-GptToImageExecutable -Name 'node.exe'
        $installer = Join-Path $repoRoot 'install.ps1'
        $accountDirectory = Join-Path $root 'accounts'
        $runtimeRoot = Join-Path $root 'session-runtime'
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $installer, '-InstallDir', $installDir, '-AccountDirectory', $accountDirectory, '-RuntimeRoot', $runtimeRoot, '-CodexHome', $codexHome, '-NodePath', $node, '-NpmPath', $fakeNpm, '-SkipDoctor')

        $firstOutput = & powershell @arguments 2>&1 | Out-String
        Assert-Equal 0 $LASTEXITCODE 'first isolated install must succeed'
        $firstConfig = [IO.File]::ReadAllText($configPath, [Text.Encoding]::UTF8)
        $installedProxy = Join-Path $installDir 'gpttoimage-mcp-proxy.mjs'
        Assert-True ($firstConfig.Contains('[features]')) 'unrelated config must remain'
        Assert-Equal 1 ([regex]::Matches($firstConfig, [regex]::Escape('# >>> gpttoimage managed block >>>')).Count) 'first install must create one block'
        Assert-True (Test-Path -LiteralPath $installedProxy -PathType Leaf) 'installer must copy the MCP proxy into the runtime'
        Assert-True ($firstConfig.Contains($installedProxy.Replace('\', '\\'))) 'managed config must launch the installed proxy'
        Assert-True ($firstConfig.Contains('"--cli"')) 'managed config must pass the upstream CLI to the proxy'
        $poolDir = Join-Path $installDir 'account-pool'
        Assert-True ($firstConfig.Contains('"--pool-runner"')) 'managed config must pass the account-pool runner to the proxy'
        Assert-True ($firstConfig.Contains((Join-Path $poolDir 'invoke-pool-mcp.ps1').Replace('\', '\\'))) 'managed config must name the installed account-pool runner'
        Assert-True ($firstConfig.Contains($accountDirectory.Replace('\', '\\'))) 'managed config must name the configured account directory'
        Assert-True (Test-Path -LiteralPath (Join-Path $poolDir 'generate-current-account.ps1') -PathType Leaf) 'installer must copy the image wrapper'
        Assert-True (Test-Path -LiteralPath (Join-Path $poolDir 'chat-current-account.ps1') -PathType Leaf) 'installer must copy the chat wrapper'
        Assert-True (Test-Path -LiteralPath (Join-Path $poolDir 'invoke-pool-mcp.ps1') -PathType Leaf) 'installer must copy the MCP pool runner'
        Assert-True (Test-Path -LiteralPath (Join-Path $poolDir 'pool-tool-client.mjs') -PathType Leaf) 'installer must copy the MCP pool client'
        $runtimeManifest = [IO.File]::ReadAllText((Join-Path $installDir 'package.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
        Assert-Equal '0.3.0' $runtimeManifest.dependencies.'chatgpt-bridge' 'installer must pin default bridge version'

        $secondOutput = & powershell @arguments 2>&1 | Out-String
        Assert-Equal 0 $LASTEXITCODE 'second isolated install must succeed'
        $secondConfig = [IO.File]::ReadAllText($configPath, [Text.Encoding]::UTF8)
        Assert-Equal 1 ([regex]::Matches($secondConfig, [regex]::Escape('# >>> gpttoimage managed block >>>')).Count) 'repeat install must retain one block'
        Assert-Equal $firstConfig $secondConfig 'repeat install must be config-idempotent'
        Assert-True ($secondOutput.Contains('Restart Codex')) 'success output must state restart requirement'
    }
    finally {
        $env:GPTTOIMAGE_TEST_FAKE_CLI = $oldFakeCli
        $env:GPTTOIMAGE_FAKE_MCP_MODE = $oldMode
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    }
}

Invoke-Test 'Installer refuses unmanaged same-name config without changing bytes' {
    $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-install-conflict-' + [guid]::NewGuid())
    $oldFakeCli = $env:GPTTOIMAGE_TEST_FAKE_CLI
    try {
        $installDir = Join-Path $root 'runtime'
        $codexHome = Join-Path $root 'codex'
        $configPath = Join-Path $codexHome 'config.toml'
        $fakeNpm = Join-Path $root 'fake-npm.cmd'
        [IO.Directory]::CreateDirectory($codexHome) | Out-Null
        $original = [Text.Encoding]::UTF8.GetBytes("[mcp_servers.chatgpt_bridge] # user-owned`ncommand = 'other'`n")
        [IO.File]::WriteAllBytes($configPath, $original)
        [IO.File]::WriteAllText($fakeNpm, "@echo off`r`nmkdir node_modules\chatgpt-bridge\dist 2>nul`r`ncopy /y `"%GPTTOIMAGE_TEST_FAKE_CLI%`" node_modules\chatgpt-bridge\dist\cli.js >nul`r`nexit /b 0`r`n", [Text.Encoding]::ASCII)
        $env:GPTTOIMAGE_TEST_FAKE_CLI = Join-Path $repoRoot 'tests\fixtures\fake-mcp.mjs'
        $node = Resolve-GptToImageExecutable -Name 'node.exe'
        $installer = Join-Path $repoRoot 'install.ps1'
        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $installer -InstallDir $installDir -CodexHome $codexHome -NodePath $node -NpmPath $fakeNpm -SkipDoctor 2>&1 | Out-String
        $exitCode = $LASTEXITCODE
        $ErrorActionPreference = $previousPreference

        Assert-True ($exitCode -ne 0) 'unmanaged same-name section must fail install'
        Assert-True ($output -match '(?i)unmanaged') 'conflict error must be actionable'
        Assert-Equal ([Convert]::ToBase64String($original)) ([Convert]::ToBase64String([IO.File]::ReadAllBytes($configPath))) 'conflict must leave config bytes unchanged'
    }
    finally {
        $env:GPTTOIMAGE_TEST_FAKE_CLI = $oldFakeCli
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    }
}

Invoke-Test 'Installer restores original config after MCP verification failure' {
    $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-install-rollback-' + [guid]::NewGuid())
    $oldFakeCli = $env:GPTTOIMAGE_TEST_FAKE_CLI
    $oldMode = $env:GPTTOIMAGE_FAKE_MCP_MODE
    try {
        $installDir = Join-Path $root 'runtime'
        $codexHome = Join-Path $root 'codex'
        $configPath = Join-Path $codexHome 'config.toml'
        $fakeNpm = Join-Path $root 'fake-npm.cmd'
        [IO.Directory]::CreateDirectory($codexHome) | Out-Null
        $original = [Text.Encoding]::UTF8.GetBytes("[features]`nnode_repl = true`n")
        [IO.File]::WriteAllBytes($configPath, $original)
        [IO.File]::WriteAllText($fakeNpm, "@echo off`r`nmkdir node_modules\chatgpt-bridge\dist 2>nul`r`ncopy /y `"%GPTTOIMAGE_TEST_FAKE_CLI%`" node_modules\chatgpt-bridge\dist\cli.js >nul`r`nexit /b 0`r`n", [Text.Encoding]::ASCII)
        $env:GPTTOIMAGE_TEST_FAKE_CLI = Join-Path $repoRoot 'tests\fixtures\fake-mcp.mjs'
        $env:GPTTOIMAGE_FAKE_MCP_MODE = 'missing-tool'
        $node = Resolve-GptToImageExecutable -Name 'node.exe'
        $installer = Join-Path $repoRoot 'install.ps1'
        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $installer -InstallDir $installDir -CodexHome $codexHome -NodePath $node -NpmPath $fakeNpm -SkipDoctor 2>&1 | Out-String
        $exitCode = $LASTEXITCODE
        $ErrorActionPreference = $previousPreference

        Assert-True ($exitCode -ne 0) 'failed MCP verification must fail install'
        Assert-True ($output.Contains('health')) 'verification failure must identify missing tool'
        Assert-Equal ([Convert]::ToBase64String($original)) ([Convert]::ToBase64String([IO.File]::ReadAllBytes($configPath))) 'verification failure must restore original bytes'
    }
    finally {
        $env:GPTTOIMAGE_TEST_FAKE_CLI = $oldFakeCli
        $env:GPTTOIMAGE_FAKE_MCP_MODE = $oldMode
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    }
}

Invoke-Test 'Verifier is read-only and detects broken installations' {
    $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-verify-' + [guid]::NewGuid())
    try {
        $installDir = Join-Path $root 'AI 项目\runtime'
        $codexHome = Join-Path $root 'codex home'
        $configPath = Join-Path $codexHome 'config.toml'
        $cliPath = Join-Path $installDir 'node_modules\chatgpt-bridge\dist\cli.js'
        $proxyPath = Join-Path $installDir 'gpttoimage-mcp-proxy.mjs'
        $poolDir = Join-Path $installDir 'account-pool'
        $poolRunnerPath = Join-Path $poolDir 'invoke-pool-mcp.ps1'
        $runtimeRoot = Join-Path $root 'session-runtime'
        $accountDirectory = Join-Path $root 'accounts'
        [IO.Directory]::CreateDirectory((Split-Path -Parent $cliPath)) | Out-Null
        [IO.Directory]::CreateDirectory($codexHome) | Out-Null
        [IO.Directory]::CreateDirectory($poolDir) | Out-Null
        Copy-Item -LiteralPath (Join-Path $repoRoot 'tests\fixtures\fake-mcp.mjs') -Destination $cliPath
        Copy-Item -LiteralPath (Join-Path $repoRoot 'scripts\chatgpt-bridge-mcp-proxy.mjs') -Destination $proxyPath
        Copy-Item -LiteralPath (Join-Path $repoRoot 'scripts\Invoke-PoolMcp.ps1') -Destination $poolRunnerPath
        Copy-Item -LiteralPath (Join-Path $repoRoot 'scripts\Invoke-CockpitImage.ps1') -Destination (Join-Path $poolDir 'generate-current-account.ps1')
        Copy-Item -LiteralPath (Join-Path $repoRoot 'scripts\Invoke-CockpitChat.ps1') -Destination (Join-Path $poolDir 'chat-current-account.ps1')
        Copy-Item -LiteralPath (Join-Path $repoRoot 'scripts\pool-tool-client.mjs') -Destination (Join-Path $poolDir 'pool-tool-client.mjs')
        Copy-Item -LiteralPath (Join-Path $repoRoot 'scripts\CockpitImage.psm1') -Destination (Join-Path $poolDir 'CockpitImage.psm1')
        Copy-Item -LiteralPath (Join-Path $repoRoot 'scripts\CockpitPool.psm1') -Destination (Join-Path $poolDir 'CockpitPool.psm1')
        Write-GptToImageUtf8NoBom -Path (Join-Path $installDir 'package.json') -Content ((New-GptToImageBridgeManifest -Version '0.3.0') + "`n")
        $node = Resolve-GptToImageExecutable -Name 'node.exe'
        $block = New-GptToImageManagedBlock -NodePath $node -ProxyPath $proxyPath -CliPath $cliPath -PoolRunnerPath $poolRunnerPath -AccountDirectory $accountDirectory -RuntimeRoot $runtimeRoot
        Write-GptToImageUtf8NoBom -Path $configPath -Content ("[features]`nnode_repl = true`n`n$block`n")
        $beforeHash = Get-TestFileHash -Path $configPath
        $beforeWrite = (Get-Item -LiteralPath $configPath).LastWriteTimeUtc
        $verifier = Join-Path $repoRoot 'verify.ps1'

        $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $verifier -InstallDir $installDir -AccountDirectory $accountDirectory -RuntimeRoot $runtimeRoot -CodexHome $codexHome -NodePath $node -SkipDoctor 2>&1 | Out-String
        Assert-Equal 0 $LASTEXITCODE 'valid isolated installation must verify'
        Assert-True ($output.Contains('generate_image')) 'verification output must show MCP tools'
        Assert-Equal $beforeHash (Get-TestFileHash -Path $configPath) 'verification must not change config bytes'
        Assert-Equal $beforeWrite (Get-Item -LiteralPath $configPath).LastWriteTimeUtc 'verification must not touch config timestamp'

        $chatWrapperPath = Join-Path $poolDir 'chat-current-account.ps1'
        Remove-Item -LiteralPath $chatWrapperPath -Force
        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $missingChatOutput = & powershell -NoProfile -ExecutionPolicy Bypass -File $verifier -InstallDir $installDir -AccountDirectory $accountDirectory -RuntimeRoot $runtimeRoot -CodexHome $codexHome -NodePath $node -SkipDoctor 2>&1 | Out-String
        $missingChatExit = $LASTEXITCODE
        $ErrorActionPreference = $previousPreference
        Assert-True ($missingChatExit -ne 0) 'missing installed chat wrapper must fail verification'
        Assert-True ($missingChatOutput -match '(?i)account-pool|runtime file|not found') 'missing chat wrapper error must be actionable'
        Copy-Item -LiteralPath (Join-Path $repoRoot 'scripts\Invoke-CockpitChat.ps1') -Destination $chatWrapperPath

        Write-GptToImageUtf8NoBom -Path $configPath -Content ("$block`n`n$block`n")
        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $duplicateOutput = & powershell -NoProfile -ExecutionPolicy Bypass -File $verifier -InstallDir $installDir -AccountDirectory $accountDirectory -RuntimeRoot $runtimeRoot -CodexHome $codexHome -NodePath $node -SkipDoctor 2>&1 | Out-String
        $duplicateExit = $LASTEXITCODE
        $ErrorActionPreference = $previousPreference
        Assert-True ($duplicateExit -ne 0) 'duplicate managed blocks must fail verification'
        Assert-True ($duplicateOutput -match '(?i)multiple|exactly one') 'duplicate-block error must be actionable'

        Write-GptToImageUtf8NoBom -Path $configPath -Content ("$block`n")
        Remove-Item -LiteralPath $proxyPath -Force
        $missingProxyHash = Get-TestFileHash -Path $configPath
        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $missingProxyOutput = & powershell -NoProfile -ExecutionPolicy Bypass -File $verifier -InstallDir $installDir -AccountDirectory $accountDirectory -RuntimeRoot $runtimeRoot -CodexHome $codexHome -NodePath $node -SkipDoctor 2>&1 | Out-String
        $missingProxyExit = $LASTEXITCODE
        $ErrorActionPreference = $previousPreference
        Assert-True ($missingProxyExit -ne 0) 'missing MCP proxy must fail verification'
        Assert-True ($missingProxyOutput -match '(?i)proxy|not found|missing') 'missing-proxy error must be actionable'
        Assert-Equal $missingProxyHash (Get-TestFileHash -Path $configPath) 'failed proxy verification must not modify config'

        Copy-Item -LiteralPath (Join-Path $repoRoot 'scripts\chatgpt-bridge-mcp-proxy.mjs') -Destination $proxyPath
        Remove-Item -LiteralPath $cliPath -Force
        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $missingOutput = & powershell -NoProfile -ExecutionPolicy Bypass -File $verifier -InstallDir $installDir -AccountDirectory $accountDirectory -RuntimeRoot $runtimeRoot -CodexHome $codexHome -NodePath $node -SkipDoctor 2>&1 | Out-String
        $missingExit = $LASTEXITCODE
        $ErrorActionPreference = $previousPreference
        Assert-True ($missingExit -ne 0) 'missing bridge CLI must fail verification'
        Assert-True ($missingOutput -match '(?i)CLI|not found|missing') 'missing-CLI error must be actionable'
    }
    finally {
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    }
}

Invoke-Test 'Uninstaller removes only managed state and is idempotent' {
    $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-uninstall-' + [guid]::NewGuid())
    try {
        $installDir = Join-Path $root 'gpttoimage\chatgpt-bridge'
        $codexHome = Join-Path $root 'codex'
        $configPath = Join-Path $codexHome 'config.toml'
        [IO.Directory]::CreateDirectory($installDir) | Out-Null
        [IO.Directory]::CreateDirectory($codexHome) | Out-Null
        Write-GptToImageUtf8NoBom -Path (Join-Path $installDir 'keep.txt') -Content 'installed'
        $node = Resolve-GptToImageExecutable -Name 'node.exe'
        $cliPath = Join-Path $installDir 'node_modules\chatgpt-bridge\dist\cli.js'
        $proxyPath = Join-Path $installDir 'gpttoimage-mcp-proxy.mjs'
        Write-GptToImageUtf8NoBom -Path $proxyPath -Content 'proxy'
        $block = New-GptToImageManagedBlock -NodePath $node -ProxyPath $proxyPath -CliPath $cliPath
        $unrelated = "[features]`nnode_repl = true`n"
        Write-GptToImageUtf8NoBom -Path $configPath -Content ("$unrelated`n$block`n")
        $uninstaller = Join-Path $repoRoot 'uninstall.ps1'

        $output = & $uninstaller -InstallDir $installDir -CodexHome $codexHome -Confirm:$false 6>&1 2>&1 | Out-String
        $after = [IO.File]::ReadAllText($configPath, [Text.Encoding]::UTF8)
        Assert-True ($after.Contains('[features]')) 'uninstall must preserve unrelated config'
        Assert-True (-not $after.Contains('gpttoimage managed block')) 'uninstall must remove managed block'
        Assert-True (Test-Path -LiteralPath $installDir -PathType Container) 'default uninstall must keep installed files'
        Assert-True (Test-Path -LiteralPath $proxyPath -PathType Leaf) 'default uninstall must preserve the installed proxy'
        Assert-True ($output.Contains($configPath)) 'uninstall output must name changed config'

        & $uninstaller -InstallDir $installDir -CodexHome $codexHome -Confirm:$false | Out-Null
        Assert-Equal $after ([IO.File]::ReadAllText($configPath, [Text.Encoding]::UTF8)) 'second uninstall must not rewrite config'

        Write-GptToImageUtf8NoBom -Path $configPath -Content ("$unrelated`n$block`n")
        & $uninstaller -InstallDir $installDir -CodexHome $codexHome -RemoveFiles -Confirm:$false | Out-Null
        Assert-True (-not (Test-Path -LiteralPath $installDir)) 'RemoveFiles must delete exact install directory'
        Assert-True (-not ([IO.File]::ReadAllText($configPath, [Text.Encoding]::UTF8).Contains('gpttoimage managed block'))) 'RemoveFiles must also remove managed config'
    }
    finally {
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    }
}

Invoke-Test 'Uninstaller WhatIf writes nothing and rejects drive roots' {
    $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-uninstall-safe-' + [guid]::NewGuid())
    try {
        $installDir = Join-Path $root 'gpttoimage\chatgpt-bridge'
        $codexHome = Join-Path $root 'codex'
        $configPath = Join-Path $codexHome 'config.toml'
        [IO.Directory]::CreateDirectory($installDir) | Out-Null
        [IO.Directory]::CreateDirectory($codexHome) | Out-Null
        Write-GptToImageUtf8NoBom -Path (Join-Path $installDir 'keep.txt') -Content 'installed'
        $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -ProxyPath (Join-Path $installDir 'gpttoimage-mcp-proxy.mjs') -CliPath (Join-Path $installDir 'cli.js')
        Write-GptToImageUtf8NoBom -Path $configPath -Content ("$block`n")
        $hash = Get-TestFileHash -Path $configPath
        $uninstaller = Join-Path $repoRoot 'uninstall.ps1'

        & $uninstaller -InstallDir $installDir -CodexHome $codexHome -RemoveFiles -WhatIf -Confirm:$false | Out-Null
        Assert-Equal $hash (Get-TestFileHash -Path $configPath) 'uninstall WhatIf must preserve config'
        Assert-True (Test-Path -LiteralPath $installDir -PathType Container) 'uninstall WhatIf must preserve files'

        $driveRoot = [IO.Path]::GetPathRoot($root)
        $rootError = ''
        try {
            & $uninstaller -InstallDir $driveRoot -CodexHome $codexHome -RemoveFiles -Confirm:$false | Out-Null
        }
        catch {
            $rootError = $_.Exception.Message
        }
        Assert-True (-not [string]::IsNullOrWhiteSpace($rootError)) 'drive-root deletion must be rejected'
        Assert-True ($rootError -match '(?i)root|drive') 'drive-root rejection must be actionable'
    }
    finally {
        if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    }
}

Write-Host "Summary: $script:Passed passed, $script:Failed failed"
if ($script:Failed -gt 0) {
    exit 1
}
exit 0
