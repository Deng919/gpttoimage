[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'gpttoimage\chatgpt-bridge'),
    [string]$PoolInstallDir,
    [string]$AccountDirectory = 'D:\CodexTools\codexID',
    [string]$RuntimeRoot = (Join-Path $env:LOCALAPPDATA 'gpttoimage\session-runtime'),
    [string]$CodexHome = (Join-Path $env:USERPROFILE '.codex'),
    [switch]$SkipDoctor,
    [string]$NodePath
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'scripts\GptToImage.psm1') -Force -ErrorAction Stop

function Resolve-VerifyPath {
    param([Parameter(Mandatory)][string]$Path)
    return [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))
}

$script:Failures = New-Object System.Collections.Generic.List[string]
function Invoke-VerificationCheck {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Action
    )

    try {
        & $Action
        Write-Host "[PASS] $Name"
    }
    catch {
        $message = $_.Exception.Message
        [void]$script:Failures.Add("${Name}: $message")
        Write-Host "[FAIL] $Name - $message"
    }
}

$installPath = Resolve-VerifyPath -Path $InstallDir
$poolPath = if ([string]::IsNullOrWhiteSpace($PoolInstallDir)) {
    if ($PSBoundParameters.ContainsKey('InstallDir')) {
        Join-Path $installPath 'account-pool'
    }
    else {
        'D:\CodexTools\gpttoimage-session'
    }
}
else {
    Resolve-VerifyPath -Path $PoolInstallDir
}
$accountPath = Resolve-VerifyPath -Path $AccountDirectory
$runtimeRootPath = Resolve-VerifyPath -Path $RuntimeRoot
$codexPath = Resolve-VerifyPath -Path $CodexHome
$configPath = Join-Path $codexPath 'config.toml'
$manifestPath = Join-Path $installPath 'package.json'
$proxyPath = Join-Path $installPath 'gpttoimage-mcp-proxy.mjs'
$bridgeCliPath = Join-Path $installPath 'node_modules\chatgpt-bridge\dist\cli.js'
$poolRunnerPath = Join-Path $poolPath 'invoke-pool-mcp.ps1'
$poolImageEntryPath = Join-Path $poolPath 'generate-current-account.ps1'
$poolChatEntryPath = Join-Path $poolPath 'chat-current-account.ps1'
$poolClientPath = Join-Path $poolPath 'pool-tool-client.mjs'
$verifierPath = Join-Path $PSScriptRoot 'scripts\verify-mcp.mjs'
$resolvedNode = $null
$bridgeVersion = $null

Invoke-VerificationCheck -Name 'Node.js executable' -Action {
    if ([string]::IsNullOrWhiteSpace($NodePath)) {
        $script:ResolvedNodeForVerify = Resolve-GptToImageExecutable -Name 'node.exe'
    }
    elseif (Test-Path -LiteralPath $NodePath -PathType Leaf) {
        $script:ResolvedNodeForVerify = (Get-Item -LiteralPath $NodePath).FullName
    }
    else {
        throw "Node.js executable not found: $NodePath"
    }
    $versionText = Invoke-GptToImageProcess -FilePath $script:ResolvedNodeForVerify -ArgumentList @('--version') | Select-Object -First 1
    if ($versionText -notmatch '^v?(\d+)\.' -or [int]$Matches[1] -lt 22) {
        throw "Node.js 22 or newer is required; found $versionText"
    }
    Write-Host "       $versionText at $script:ResolvedNodeForVerify"
}
$resolvedNode = $script:ResolvedNodeForVerify

Invoke-VerificationCheck -Name 'Runtime manifest and pinned bridge version' -Action {
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        throw "Runtime manifest not found: $manifestPath"
    }
    $manifest = [IO.File]::ReadAllText($manifestPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
    $version = [string]$manifest.dependencies.'chatgpt-bridge'
    if ($version -notmatch '^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$') {
        throw 'Runtime manifest does not contain an exact chatgpt-bridge version.'
    }
    $script:BridgeVersionForVerify = $version
    Write-Host "       chatgpt-bridge@$version"
}
$bridgeVersion = $script:BridgeVersionForVerify

Invoke-VerificationCheck -Name 'Bridge CLI entry' -Action {
    if (-not (Test-Path -LiteralPath $bridgeCliPath -PathType Leaf)) {
        throw "Bridge CLI not found: $bridgeCliPath"
    }
    Write-Host "       $bridgeCliPath"
}

Invoke-VerificationCheck -Name 'Account-pool MCP proxy' -Action {
    if (-not (Test-Path -LiteralPath $proxyPath -PathType Leaf)) {
        throw "MCP proxy not found: $proxyPath"
    }
    Write-Host "       $proxyPath"
}

Invoke-VerificationCheck -Name 'Cockpit account-pool runtime' -Action {
    foreach ($required in @(
        $poolRunnerPath,
        $poolImageEntryPath,
        $poolChatEntryPath,
        $poolClientPath,
        (Join-Path $poolPath 'CockpitImage.psm1'),
        (Join-Path $poolPath 'CockpitPool.psm1')
    )) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            throw "Account-pool runtime file not found: $required"
        }
    }
    Write-Host "       $poolPath"
}

Invoke-VerificationCheck -Name 'Managed Codex MCP configuration' -Action {
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
        throw "Codex config not found: $configPath"
    }
    if ([string]::IsNullOrWhiteSpace($resolvedNode)) {
        throw 'Cannot validate MCP paths because Node.js resolution failed.'
    }
    $config = [IO.File]::ReadAllText($configPath, [Text.Encoding]::UTF8).Replace("`r`n", "`n").Replace("`r", "`n")
    $begin = [regex]::Matches($config, '(?m)^# >>> gpttoimage managed block >>>$').Count
    $end = [regex]::Matches($config, '(?m)^# <<< gpttoimage managed block <<<$').Count
    if ($begin -ne 1 -or $end -ne 1) {
        throw "Expected exactly one managed block; found begin=$begin end=$end."
    }
    $expected = New-GptToImageManagedBlock `
        -NodePath $resolvedNode `
        -ProxyPath $proxyPath `
        -CliPath $bridgeCliPath `
        -PoolRunnerPath $poolRunnerPath `
        -AccountDirectory $accountPath `
        -RuntimeRoot $runtimeRootPath
    if (-not $config.Contains($expected)) {
        throw 'Managed block paths or timeout settings do not match this installation.'
    }
    Write-Host "       $configPath"
}

$previousCodexHome = $env:CODEX_HOME
try {
    $env:CODEX_HOME = $codexPath
    if (-not $SkipDoctor) {
        Invoke-VerificationCheck -Name 'Cockpit account-pool scan' -Action {
            if (-not (Test-Path -LiteralPath $poolImageEntryPath -PathType Leaf)) {
                throw "Account-pool image wrapper not found: $poolImageEntryPath"
            }
            if ([string]::IsNullOrWhiteSpace($resolvedNode)) {
                throw 'Cannot scan the account pool because Node.js resolution failed.'
            }
            $powershellPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
            Invoke-GptToImageProcess -FilePath $powershellPath -ArgumentList @(
                '-NoProfile'
                '-NonInteractive'
                '-ExecutionPolicy'
                'Bypass'
                '-File'
                $poolImageEntryPath
                '-Prompt'
                'gpttoimage verification'
                '-Out'
                (Join-Path $installPath 'account-pool-dry-run.png')
                '-DryRun'
                '-AccountDirectory'
                $accountPath
                '-NodePath'
                $resolvedNode
                '-BridgeCliPath'
                $bridgeCliPath
            ) -WorkingDirectory $installPath | Out-Host
        }
    }

    Invoke-VerificationCheck -Name 'MCP initialize and required tools' -Action {
        if (-not (Test-Path -LiteralPath $proxyPath -PathType Leaf)) {
            throw "MCP proxy not found: $proxyPath"
        }
        if (-not (Test-Path -LiteralPath $bridgeCliPath -PathType Leaf)) {
            throw "Bridge CLI not found: $bridgeCliPath"
        }
        if ([string]::IsNullOrWhiteSpace($resolvedNode)) {
            throw 'Cannot verify MCP because Node.js resolution failed.'
        }
        Invoke-GptToImageProcess -FilePath $resolvedNode -ArgumentList @(
            $verifierPath
            '--node'
            $resolvedNode
            '--cli'
            $proxyPath
            '--timeout'
            '30000'
            "--server-arg=--cli=$bridgeCliPath"
            "--server-arg=--pool-runner=$poolRunnerPath"
            "--server-arg=--account-directory=$accountPath"
            "--server-arg=--runtime-root=$runtimeRootPath"
        ) -WorkingDirectory $installPath | Out-Host
    }
}
finally {
    $env:CODEX_HOME = $previousCodexHome
}

if ($script:Failures.Count -gt 0) {
    Write-Host "Verification failed with $($script:Failures.Count) issue(s)."
    foreach ($failure in $script:Failures) { Write-Host " - $failure" }
    exit 1
}

Write-Host "Verification passed for chatgpt-bridge@$bridgeVersion."
exit 0
