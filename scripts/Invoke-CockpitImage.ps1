[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Prompt,
    [Parameter(Mandatory)][string]$Out,
    [string]$Size = '1024x1024',
    [string]$Quality = 'high',
    [Alias('References')][string[]]$Reference = @(),
    [switch]$DryRun,
    [string]$CockpitPath = 'D:\CodexTools\codexID\codexID.txt',
    [string]$RuntimeDirectory = (Join-Path $env:LOCALAPPDATA 'gpttoimage\session-runtime'),
    [string]$NodePath = 'C:\Users\xun\AppData\Local\Programs\nodejs\node.exe',
    [string]$BridgeCliPath = ('D:\Desktop\AI' + [char]0x76F8 + [char]0x5173 + '\chatgpt-bridge\node_modules\chatgpt-bridge\dist\cli.js')
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'CockpitImage.psm1') -Force -ErrorAction Stop

try {
    $result = Invoke-CockpitImage `
        -Prompt $Prompt `
        -Out $Out `
        -Size $Size `
        -Quality $Quality `
        -Reference $Reference `
        -DryRun:$DryRun `
        -CockpitPath $CockpitPath `
        -RuntimeDirectory $RuntimeDirectory `
        -NodePath $NodePath `
        -BridgeCliPath $BridgeCliPath

    [Console]::Out.WriteLine((ConvertTo-Json -InputObject $result -Depth 10 -Compress))
    exit 0
}
catch {
    $errorResult = [ordered]@{
        ok = $false
        error = $_.Exception.Message
    }
    [Console]::Error.WriteLine((ConvertTo-Json -InputObject $errorResult -Compress))
    exit 1
}
