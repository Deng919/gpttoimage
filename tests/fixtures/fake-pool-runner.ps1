param(
    [Parameter(Mandatory)][string]$BridgeCliPath,
    [Parameter(Mandatory)][string]$NodePath,
    [Parameter(Mandatory)][string]$AccountDirectory,
    [Parameter(Mandatory)][string]$RuntimeRoot
)

$request = [Console]::In.ReadToEnd() | ConvertFrom-Json -ErrorAction Stop
$capturePath = $env:GPTTOIMAGE_FAKE_CAPTURE
if (-not [string]::IsNullOrWhiteSpace($capturePath)) {
    $capture = [ordered]@{
        kind = 'tool'
        name = [string]$request.name
        args = $request.arguments
    } | ConvertTo-Json -Depth 10 -Compress
    [IO.File]::AppendAllText($capturePath, "$capture`n", (New-Object Text.UTF8Encoding($false)))
}

$arguments = $request.arguments
if ([string]$arguments.prompt -like '*slow*') { Start-Sleep -Milliseconds 150 }
if ($request.name -eq 'chat') {
    $model = [string]$arguments.model
    if ($model -like '*unsupported*') {
        $result = @{
            isError = $true
            content = @(@{
                type = 'text'
                text = "The '$model' model is not supported when using Codex with a ChatGPT account."
            })
        }
    }
    elseif ($model -like '*auth-error*' -or $model -like '*generic-error*') {
        $text = if ($model -like '*auth-error*') { 'AUTH_MISSING' } else { 'ordinary upstream failure' }
        $result = @{ isError = $true; content = @(@{ type = 'text'; text = $text }) }
    }
    else {
        $payload = @{ model = $model; args = $arguments } | ConvertTo-Json -Depth 10 -Compress
        $result = @{ content = @(@{ type = 'text'; text = $payload }) }
    }
}
else {
    $payload = @{ name = [string]$request.name; args = $arguments } | ConvertTo-Json -Depth 10 -Compress
    $result = @{ content = @(@{ type = 'text'; text = $payload }) }
}

[Console]::Out.WriteLine(($result | ConvertTo-Json -Depth 10 -Compress))
