[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [string]$InstallDir = 'D:\CodexTools\gpttoimage-session',
    [string]$AgentsPath = (Join-Path $env:USERPROFILE '.codex\AGENTS.md')
)

$ErrorActionPreference = 'Stop'
$beginMarker = '<!-- >>> gpttoimage cockpit wrapper >>> -->'
$endMarker = '<!-- <<< gpttoimage cockpit wrapper <<< -->'

function Resolve-InstallerPath {
    param([Parameter(Mandatory)][string]$Path)
    return [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))
}

function Assert-InstallerSafeDirectory {
    param([Parameter(Mandatory)][string]$Path)

    $root = [IO.Path]::GetPathRoot($Path)
    if ($Path.TrimEnd('\') -ieq $root.TrimEnd('\')) {
        throw 'InstallDir cannot be a drive root.'
    }
}

function ConvertTo-InstallerLf {
    param([AllowEmptyString()][string]$Text)
    return $Text.Replace("`r`n", "`n").Replace("`r", "`n")
}

function New-CockpitAgentBlock {
    param([Parameter(Mandatory)][string]$WrapperPath)

    return @(
        $beginMarker
        '## Local Cockpit Account Pool'
        ''
        'This machine has a per-invocation Cockpit account pool for ChatGPT subscription/web-backed image generation and chat.'
        ('- Wrapper: `{0}`' -f $WrapperPath)
        '- Account source: `D:\CodexTools\codexID`; the wrapper scans top-level `*.txt` and `*.json` files without recursing into subdirectories.'
        '- Each TXT or JSON file is a Cockpit JSON array and may contain multiple accounts per file. Invalid files or entries are skipped when other valid accounts remain.'
        '- Different accounts may run concurrently. The same account remains serialized even if it appears in more than one file.'
        '- `chatgpt_bridge.generate_image`, `chatgpt_bridge.chat`, and `chatgpt_bridge.health` use this same account pool when the unified MCP installer is active.'
        '- For local-subscription image generation without an explicit MCP request, use this wrapper. An explicit MCP request may use the MCP tool; both routes select from the same pool.'
        '- For `chatgpt_bridge.chat`, normally omit `model`; the installed MCP proxy dynamically selects a current eligible Codex text model for every call.'
        '- If the user explicitly supplies `model`, pass it exactly. The proxy will not replace it, and the agent must not add its own model fallback loop.'
        '- For image generation through the local ChatGPT subscription, call the wrapper with `powershell -NoProfile -ExecutionPolicy Bypass -File <wrapper> -Prompt <text> -Out <absolute PNG>`, plus optional `-Size` and `-Quality`.'
        '- `-Reference` accepts a PowerShell array of up to eight values. All local reference paths must be on the same filesystem root. For multiple references, use `powershell -NoProfile -ExecutionPolicy Bypass -Command "& ''<wrapper>'' ... -Reference @(''a.png'',''b.png'')"`.'
        '- The wrapper re-reads the Cockpit file for every call. Replacing that file changes the account used by the next image generation without restarting Codex.'
        '- Never print, copy, summarize, or log token, email, account ID, session, or temporary auth contents.'
        '- Do not silently fall back to another account or image service when the wrapper reports an authentication or validation error.'
        '- Higher-priority instructions and an explicit user choice of another image tool still take precedence.'
        $endMarker
    ) -join "`n"
}

function Set-CockpitAgentBlock {
    param(
        [AllowEmptyString()][string]$ExistingText,
        [Parameter(Mandatory)][string]$Block
    )

    $text = ConvertTo-InstallerLf -Text $ExistingText
    $beginPattern = '(?m)^' + [regex]::Escape($beginMarker) + '$'
    $endPattern = '(?m)^' + [regex]::Escape($endMarker) + '$'
    $beginCount = [regex]::Matches($text, $beginPattern).Count
    $endCount = [regex]::Matches($text, $endPattern).Count
    if ($beginCount -ne $endCount -or $beginCount -gt 1) {
        throw 'AGENTS.md contains malformed gpttoimage Cockpit wrapper markers.'
    }

    $normalizedBlock = (ConvertTo-InstallerLf -Text $Block).Trim("`n")
    if ($beginCount -eq 1) {
        $managedPattern = '(?ms)^' + [regex]::Escape($beginMarker) + '$\n.*?^' + [regex]::Escape($endMarker) + '$(?:\n|$)'
        $matches = [regex]::Matches($text, $managedPattern)
        if ($matches.Count -ne 1) {
            throw 'AGENTS.md contains malformed gpttoimage Cockpit wrapper markers.'
        }
        $text = $text.Remove($matches[0].Index, $matches[0].Length)
    }

    $base = $text.TrimEnd("`n")
    if ($base.Length -eq 0) {
        return "$normalizedBlock`n"
    }
    return "$base`n`n$normalizedBlock`n"
}

$resolvedInstallDir = Resolve-InstallerPath -Path $InstallDir
$resolvedAgentsPath = Resolve-InstallerPath -Path $AgentsPath
Assert-InstallerSafeDirectory -Path $resolvedInstallDir

$sourceModule = Join-Path $PSScriptRoot 'scripts\CockpitImage.psm1'
$sourcePoolModule = Join-Path $PSScriptRoot 'scripts\CockpitPool.psm1'
$sourceEntry = Join-Path $PSScriptRoot 'scripts\Invoke-CockpitImage.ps1'
$sourceChatEntry = Join-Path $PSScriptRoot 'scripts\Invoke-CockpitChat.ps1'
$sourceMcpEntry = Join-Path $PSScriptRoot 'scripts\Invoke-PoolMcp.ps1'
$sourceMcpClient = Join-Path $PSScriptRoot 'scripts\pool-tool-client.mjs'
if (-not [IO.File]::Exists($sourceModule) -or
    -not [IO.File]::Exists($sourcePoolModule) -or
    -not [IO.File]::Exists($sourceEntry) -or
    -not [IO.File]::Exists($sourceChatEntry) -or
    -not [IO.File]::Exists($sourceMcpEntry) -or
    -not [IO.File]::Exists($sourceMcpClient)) {
    throw 'Cockpit wrapper source files are missing from this repository.'
}

$installedModule = Join-Path $resolvedInstallDir 'CockpitImage.psm1'
$installedPoolModule = Join-Path $resolvedInstallDir 'CockpitPool.psm1'
$installedEntry = Join-Path $resolvedInstallDir 'generate-current-account.ps1'
$installedChatEntry = Join-Path $resolvedInstallDir 'chat-current-account.ps1'
$installedMcpEntry = Join-Path $resolvedInstallDir 'invoke-pool-mcp.ps1'
$installedMcpClient = Join-Path $resolvedInstallDir 'pool-tool-client.mjs'
if ($PSCmdlet.ShouldProcess($resolvedInstallDir, 'Install Cockpit account image wrapper')) {
    [void][IO.Directory]::CreateDirectory($resolvedInstallDir)
    Copy-Item -LiteralPath $sourceModule -Destination $installedModule -Force -ErrorAction Stop
    Copy-Item -LiteralPath $sourcePoolModule -Destination $installedPoolModule -Force -ErrorAction Stop
    Copy-Item -LiteralPath $sourceEntry -Destination $installedEntry -Force -ErrorAction Stop
    Copy-Item -LiteralPath $sourceChatEntry -Destination $installedChatEntry -Force -ErrorAction Stop
    Copy-Item -LiteralPath $sourceMcpEntry -Destination $installedMcpEntry -Force -ErrorAction Stop
    Copy-Item -LiteralPath $sourceMcpClient -Destination $installedMcpClient -Force -ErrorAction Stop
}

$existingAgentsText = ''
$agentsExists = [IO.File]::Exists($resolvedAgentsPath)
if ($agentsExists) {
    $existingAgentsText = [IO.File]::ReadAllText($resolvedAgentsPath, [Text.Encoding]::UTF8)
}
$block = New-CockpitAgentBlock -WrapperPath $installedEntry
$updatedAgentsText = Set-CockpitAgentBlock -ExistingText $existingAgentsText -Block $block
$backupPath = $null

if ($updatedAgentsText -cne $existingAgentsText -and $PSCmdlet.ShouldProcess($resolvedAgentsPath, 'Back up and update Cockpit image Agent routing')) {
    $agentsParent = Split-Path -Parent $resolvedAgentsPath
    [void][IO.Directory]::CreateDirectory($agentsParent)
    if ($agentsExists) {
        $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
        $backupPath = "$resolvedAgentsPath.gpttoimage-$timestamp.bak"
        [IO.File]::Copy($resolvedAgentsPath, $backupPath, $false)
    }

    $temporaryPath = Join-Path $agentsParent ("AGENTS.md.gpttoimage-write-{0}.tmp" -f [guid]::NewGuid().ToString('N'))
    try {
        [IO.File]::WriteAllText($temporaryPath, $updatedAgentsText, (New-Object Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $temporaryPath -Destination $resolvedAgentsPath -Force -ErrorAction Stop
    }
    finally {
        if ([IO.File]::Exists($temporaryPath)) { [IO.File]::Delete($temporaryPath) }
    }
}

Write-Host "Installed wrapper: $installedEntry"
Write-Host "Installed chat wrapper: $installedChatEntry"
Write-Host "Installed MCP pool runner: $installedMcpEntry"
Write-Host "Installed module: $installedModule"
Write-Host "Installed pool module: $installedPoolModule"
Write-Host "Agent instructions: $resolvedAgentsPath"
if ($backupPath) { Write-Host "Agent backup: $backupPath" }
