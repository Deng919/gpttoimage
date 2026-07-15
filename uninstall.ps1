[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'gpttoimage\chatgpt-bridge'),
    [string]$CodexHome = (Join-Path $env:USERPROFILE '.codex'),
    [switch]$RemoveFiles
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'scripts\GptToImage.psm1') -Force -ErrorAction Stop

function Resolve-UninstallPath {
    param([Parameter(Mandatory)][string]$Path)
    return [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path))
}

$installPathWasExplicit = $PSBoundParameters.ContainsKey('InstallDir')
$installPath = Resolve-UninstallPath -Path $InstallDir
$codexPath = Resolve-UninstallPath -Path $CodexHome
$configPath = Join-Path $codexPath 'config.toml'

if ($RemoveFiles) {
    $root = [IO.Path]::GetPathRoot($installPath)
    if ($installPath.TrimEnd('\', '/') -eq $root.TrimEnd('\', '/')) {
        throw "Refusing to remove a drive root: $installPath"
    }
    if (-not $installPathWasExplicit) {
        $parentName = Split-Path -Leaf (Split-Path -Parent $installPath)
        if ($parentName -ne 'gpttoimage') {
            throw "Default install path is outside the expected gpttoimage directory: $installPath"
        }
    }
}

if (Test-Path -LiteralPath $configPath -PathType Leaf) {
    $config = [IO.File]::ReadAllText($configPath, [Text.Encoding]::UTF8)
    $beginCount = [regex]::Matches($config, '(?m)^# >>> gpttoimage managed block >>>\r?$').Count
    $endCount = [regex]::Matches($config, '(?m)^# <<< gpttoimage managed block <<<\r?$').Count
    if ($beginCount -eq 0 -and $endCount -eq 0) {
        Write-Host "No gpttoimage managed block found in $configPath"
    }
    else {
        $updated = Remove-GptToImageManagedBlock -ConfigText $config
        if ($PSCmdlet.ShouldProcess($configPath, 'Remove the gpttoimage managed MCP block')) {
            $backupPath = Backup-GptToImageFile -Path $configPath
            $temporaryPath = Join-Path $codexPath ("config.toml.gpttoimage-uninstall-{0}.tmp" -f [guid]::NewGuid().ToString('N'))
            try {
                Write-GptToImageUtf8NoBom -Path $temporaryPath -Content $updated
                Move-Item -LiteralPath $temporaryPath -Destination $configPath -Force
            }
            finally {
                if (Test-Path -LiteralPath $temporaryPath) { Remove-Item -LiteralPath $temporaryPath -Force }
            }
            Write-Output "Removed managed MCP config from: $configPath"
            Write-Output "Config backup: $backupPath"
        }
    }
}
else {
    Write-Host "Codex config does not exist: $configPath"
}

if ($RemoveFiles) {
    if (Test-Path -LiteralPath $installPath -PathType Container) {
        if ($PSCmdlet.ShouldProcess($installPath, 'Remove the gpttoimage installation directory')) {
            Remove-Item -LiteralPath $installPath -Recurse -Force
            Write-Output "Removed installation directory: $installPath"
        }
    }
    else {
        Write-Host "Installation directory does not exist: $installPath"
    }
}
else {
    Write-Host "Installed files were kept at: $installPath"
    Write-Host 'Run again with -RemoveFiles to delete them.'
}
