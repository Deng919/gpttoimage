[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'gpttoimage\chatgpt-bridge'),
    [string]$CodexHome = (Join-Path $env:USERPROFILE '.codex'),
    [ValidatePattern('^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$')]
    [string]$BridgeVersion = '0.3.0',
    [switch]$SkipDoctor,
    [string]$NodePath,
    [string]$NpmPath
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'scripts\GptToImage.psm1') -Force -ErrorAction Stop

function Resolve-InstallerPath {
    param([Parameter(Mandatory)][string]$Path)
    return [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))
}

function Resolve-ExplicitExecutable {
    param(
        [string]$ExplicitPath,
        [Parameter(Mandatory)][string]$FallbackName
    )

    if ([string]::IsNullOrWhiteSpace($ExplicitPath)) {
        return Resolve-GptToImageExecutable -Name $FallbackName
    }
    if (-not (Test-Path -LiteralPath $ExplicitPath -PathType Leaf)) {
        throw "Executable not found: $ExplicitPath"
    }
    return (Get-Item -LiteralPath $ExplicitPath -ErrorAction Stop).FullName
}

$installPath = Resolve-InstallerPath -Path $InstallDir
$codexPath = Resolve-InstallerPath -Path $CodexHome
$sourceProxyPath = Join-Path $PSScriptRoot 'scripts\chatgpt-bridge-mcp-proxy.mjs'
$configPath = Join-Path $codexPath 'config.toml'
$authPath = Join-Path $codexPath 'auth.json'
$installRoot = [IO.Path]::GetPathRoot($installPath)
if ($installPath.TrimEnd('\', '/') -eq $installRoot.TrimEnd('\', '/')) {
    throw "InstallDir cannot be a drive root: $installPath"
}
if (-not (Test-Path -LiteralPath $sourceProxyPath -PathType Leaf)) {
    throw "MCP proxy source not found: $sourceProxyPath"
}

$resolvedNode = Resolve-ExplicitExecutable -ExplicitPath $NodePath -FallbackName 'node.exe'
$resolvedNpm = Resolve-ExplicitExecutable -ExplicitPath $NpmPath -FallbackName 'npm.cmd'
$nodeVersionText = (Invoke-GptToImageProcess -FilePath $resolvedNode -ArgumentList @('--version') | Select-Object -First 1)
if ($nodeVersionText -notmatch '^v?(\d+)\.') {
    throw "Unable to parse Node.js version: $nodeVersionText"
}
if ([int]$Matches[1] -lt 22) {
    throw "Node.js 22 or newer is required; found $nodeVersionText"
}

if (-not $SkipDoctor -and -not (Test-Path -LiteralPath $authPath -PathType Leaf)) {
    throw "Codex OAuth file not found: $authPath. Sign in to Codex first."
}

$installApproved = $PSCmdlet.ShouldProcess($installPath, "Install chatgpt-bridge@$BridgeVersion")
$configApproved = $PSCmdlet.ShouldProcess($configPath, 'Register chatgpt_bridge MCP server')
if (-not ($installApproved -and $configApproved)) {
    Write-Host "Install target: $installPath"
    Write-Host "Codex config target: $configPath"
    return
}

$runtimeManifestPath = Join-Path $installPath 'package.json'
$installedProxyPath = Join-Path $installPath 'gpttoimage-mcp-proxy.mjs'
$bridgeCliPath = Join-Path $installPath 'node_modules\chatgpt-bridge\dist\cli.js'
$verifierPath = Join-Path $PSScriptRoot 'scripts\verify-mcp.mjs'
$temporaryConfigPath = Join-Path $codexPath ("config.toml.gpttoimage-{0}.tmp" -f [guid]::NewGuid().ToString('N'))
$configExisted = Test-Path -LiteralPath $configPath -PathType Leaf
$configChanged = $false
$backupPath = $null
$previousCodexHome = $env:CODEX_HOME

try {
    $env:CODEX_HOME = $codexPath
    [void][IO.Directory]::CreateDirectory($installPath)
    $runtimeManifest = New-GptToImageBridgeManifest -Version $BridgeVersion
    Write-GptToImageUtf8NoBom -Path $runtimeManifestPath -Content ($runtimeManifest + "`n")

    Write-Host "Installing chatgpt-bridge@$BridgeVersion into $installPath"
    Invoke-GptToImageProcess -FilePath $resolvedNpm -ArgumentList @(
        'install'
        '--save-exact'
        '--ignore-scripts=false'
    ) -WorkingDirectory $installPath | Out-Host

    if (-not (Test-Path -LiteralPath $bridgeCliPath -PathType Leaf)) {
        throw "Installed bridge CLI not found: $bridgeCliPath"
    }
    Copy-Item -LiteralPath $sourceProxyPath -Destination $installedProxyPath -Force -ErrorAction Stop

    if (-not $SkipDoctor) {
        Write-Host 'Running chatgpt-bridge doctor...'
        Invoke-GptToImageProcess -FilePath $resolvedNode -ArgumentList @($bridgeCliPath, 'doctor') -WorkingDirectory $installPath | Out-Host
    }

    $existingConfig = if ($configExisted) {
        [IO.File]::ReadAllText($configPath, [Text.Encoding]::UTF8)
    }
    else {
        ''
    }
    $managedBlock = New-GptToImageManagedBlock -NodePath $resolvedNode -ProxyPath $installedProxyPath -CliPath $bridgeCliPath
    $updatedConfig = Set-GptToImageManagedBlock -ConfigText $existingConfig -ManagedBlock $managedBlock

    [void][IO.Directory]::CreateDirectory($codexPath)
    if ($configExisted) {
        $backupPath = Backup-GptToImageFile -Path $configPath
    }
    Write-GptToImageUtf8NoBom -Path $temporaryConfigPath -Content $updatedConfig
    if ($configExisted) {
        Move-Item -LiteralPath $temporaryConfigPath -Destination $configPath -Force
    }
    else {
        [IO.File]::Move($temporaryConfigPath, $configPath)
    }
    $configChanged = $true

    Write-Host 'Verifying MCP initialize and tools/list...'
    Invoke-GptToImageProcess -FilePath $resolvedNode -ArgumentList @(
        $verifierPath
        '--node'
        $resolvedNode
        '--cli'
        $installedProxyPath
        '--timeout'
        '30000'
        "--server-arg=--cli=$bridgeCliPath"
    ) -WorkingDirectory $installPath | Out-Host

    Write-Host "Installed chatgpt-bridge version: $BridgeVersion"
    Write-Host "Installed MCP proxy: $installedProxyPath"
    Write-Host "Codex config: $configPath"
    if ($backupPath) { Write-Host "Config backup: $backupPath" }
    Write-Host 'Restart Codex before using chatgpt_bridge.'
}
catch {
    if ($configChanged) {
        if ($configExisted -and $backupPath -and (Test-Path -LiteralPath $backupPath -PathType Leaf)) {
            $rollbackPath = Join-Path $codexPath ("config.toml.gpttoimage-rollback-{0}.tmp" -f [guid]::NewGuid().ToString('N'))
            try {
                Copy-Item -LiteralPath $backupPath -Destination $rollbackPath -ErrorAction Stop
                Move-Item -LiteralPath $rollbackPath -Destination $configPath -Force
            }
            finally {
                if (Test-Path -LiteralPath $rollbackPath) { Remove-Item -LiteralPath $rollbackPath -Force }
            }
            Write-Warning "MCP verification failed; restored config from $backupPath"
        }
        elseif (-not $configExisted -and (Test-Path -LiteralPath $configPath -PathType Leaf)) {
            Remove-Item -LiteralPath $configPath -Force
            Write-Warning 'MCP verification failed; removed the newly created Codex config.'
        }
    }
    throw
}
finally {
    $env:CODEX_HOME = $previousCodexHome
    if (Test-Path -LiteralPath $temporaryConfigPath) {
        Remove-Item -LiteralPath $temporaryConfigPath -Force
    }
}
