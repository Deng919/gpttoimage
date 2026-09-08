[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Prompt,
    [Parameter(Mandatory)][string]$Out,
    [string]$Size = '1024x1024',
    [string]$Quality = 'high',
    [Alias('References')][string[]]$Reference = @(),
    [switch]$DryRun,
    [string]$AccountDirectory = 'D:\CodexTools\codexID',
    [Alias('CockpitPath')][string]$AccountFile,
    [ValidateRange(1, 2147483647)][Nullable[int]]$AccountIndex,
    [ValidateRange(1, 86400)][int]$QueueTimeoutSeconds = 600,
    [string]$RuntimeDirectory = (Join-Path $env:LOCALAPPDATA 'gpttoimage\session-runtime'),
    [string]$NodePath,
    [string]$BridgeCliPath = (Join-Path $env:LOCALAPPDATA 'gpttoimage\chatgpt-bridge\node_modules\chatgpt-bridge\dist\cli.js')
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'CockpitImage.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'CockpitPool.psm1') -Force -ErrorAction Stop

if ([string]::IsNullOrWhiteSpace($NodePath)) {
    $nodeCommand = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $nodeCommand) { throw 'Required executable not found: node.exe' }
    $NodePath = $nodeCommand.Source
}

try {
    $parameters = @{
        Prompt = $Prompt
        Out = $Out
        Size = $Size
        Quality = $Quality
        Reference = $Reference
        DryRun = $DryRun
        AccountDirectory = $AccountDirectory
        QueueTimeoutSeconds = $QueueTimeoutSeconds
        RuntimeRoot = $RuntimeDirectory
        NodePath = $NodePath
        BridgeCliPath = $BridgeCliPath
    }
    if (-not [string]::IsNullOrWhiteSpace($AccountFile)) {
        $parameters.AccountFile = $AccountFile
    }
    if ($PSBoundParameters.ContainsKey('AccountIndex') -and $null -ne $AccountIndex) {
        $parameters.AccountIndex = [int]$AccountIndex
    }

    $result = Invoke-CockpitPoolImage @parameters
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
