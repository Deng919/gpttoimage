[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$RequestPath,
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

function Read-ChatRequest {
    param([Parameter(Mandatory)][string]$Path)

    if (-not [IO.Path]::IsPathRooted($Path)) { throw 'RequestPath must be absolute.' }
    if (-not [IO.File]::Exists($Path)) { throw 'Chat request file was not found.' }
    try {
        $text = (New-Object Text.UTF8Encoding($false, $true)).GetString([IO.File]::ReadAllBytes($Path))
        $request = $text | ConvertFrom-Json -ErrorAction Stop
    }
    catch { throw 'Chat request file must contain valid UTF-8 JSON.' }

    if ($null -eq $request -or $request.PSObject.Properties.Name -notcontains 'messages') {
        throw 'Chat request must contain messages.'
    }
    $systemParts = New-Object System.Collections.Generic.List[string]
    $promptParts = New-Object System.Collections.Generic.List[string]
    foreach ($message in @($request.messages)) {
        if ($null -eq $message -or $message.role -isnot [string] -or $message.content -isnot [string]) {
            throw 'Each chat message must contain string role and content fields.'
        }
        if ([string]::IsNullOrWhiteSpace([string]$message.content)) { continue }
        if ($message.role -in @('system', 'developer')) {
            [void]$systemParts.Add([string]$message.content)
        }
        else {
            [void]$promptParts.Add(("{0}: {1}" -f ([string]$message.role).ToUpperInvariant(), [string]$message.content))
        }
    }
    if ($promptParts.Count -eq 0) { throw 'Chat request contains no user content.' }
    $model = ''
    if ($request.PSObject.Properties.Name -contains 'model' -and $request.model -is [string]) {
        $model = [string]$request.model
    }
    return [pscustomobject]@{
        Prompt = $promptParts -join "`n`n"
        System = $systemParts -join "`n`n"
        Model = $model
    }
}

try {
    if ([string]::IsNullOrWhiteSpace($NodePath)) {
        $nodeCommand = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -eq $nodeCommand) { throw 'Required executable not found: node.exe' }
        $NodePath = $nodeCommand.Source
    }
    $request = Read-ChatRequest -Path $RequestPath
    $parameters = @{
        Prompt = $request.Prompt
        System = $request.System
        Model = $request.Model
        DryRun = $DryRun
        AccountDirectory = $AccountDirectory
        QueueTimeoutSeconds = $QueueTimeoutSeconds
        RuntimeRoot = $RuntimeDirectory
        NodePath = $NodePath
        BridgeCliPath = $BridgeCliPath
    }
    if (-not [string]::IsNullOrWhiteSpace($AccountFile)) { $parameters.AccountFile = $AccountFile }
    if ($PSBoundParameters.ContainsKey('AccountIndex') -and $null -ne $AccountIndex) {
        $parameters.AccountIndex = [int]$AccountIndex
    }

    $result = Invoke-CockpitPoolChat @parameters
    [Console]::Out.WriteLine((ConvertTo-Json -InputObject $result -Depth 10 -Compress))
    exit 0
}
catch {
    $errorResult = [ordered]@{ ok = $false; error = $_.Exception.Message }
    [Console]::Error.WriteLine((ConvertTo-Json -InputObject $errorResult -Compress))
    exit 1
}
