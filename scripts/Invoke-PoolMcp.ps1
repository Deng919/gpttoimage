[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$BridgeCliPath,
    [Parameter(Mandatory)][string]$NodePath,
    [string]$AccountDirectory = 'D:\CodexTools\codexID',
    [string]$RuntimeRoot = (Join-Path $env:LOCALAPPDATA 'gpttoimage\session-runtime')
)

$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = New-Object Text.UTF8Encoding($false)
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
Import-Module (Join-Path $PSScriptRoot 'CockpitImage.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'CockpitPool.psm1') -Force
$imageModule = Get-Module CockpitImage
$poolModule = Get-Module CockpitPool
$lease = $null
$outputLease = $null
try {
    $requestText = [Console]::In.ReadToEnd()
    $request = $requestText | ConvertFrom-Json -ErrorAction Stop
    $requestDeadline = [DateTimeOffset]::UtcNow.AddSeconds(20)
    if ($request.name -notin @('generate_image', 'chat', 'health')) { throw 'Unsupported pool tool.' }
    if (-not [IO.File]::Exists($BridgeCliPath) -or -not [IO.File]::Exists($NodePath)) {
        throw 'The shared bridge installation is missing.'
    }
    if ($request.name -eq 'generate_image') {
        $argsObject = $request.arguments
        $size = if ($argsObject.size) { $argsObject.size } else { '1024x1024' }
        $quality = if ($argsObject.quality) { $argsObject.quality } else { 'high' }
        Assert-CockpitImageArguments -Prompt $argsObject.prompt -Out $argsObject.out -Size $size -Quality $quality -Reference @($argsObject.references | Where-Object { $null -ne $_ })
        $outputLease = Enter-CockpitImageOutputLease -Out $argsObject.out -Deadline $requestDeadline
    }
    $lease = & $poolModule {
        param($directory, $deadline)
        # Fail immediately for malformed/empty pools; only busy accounts should queue.
        $null = Get-CockpitPoolSnapshot -AccountDirectory $directory
        Enter-CockpitPoolCandidate -AccountDirectory $directory -Deadline $deadline
    } $AccountDirectory $requestDeadline

    $resultText = & $imageModule {
        param($candidate, $runtimeRoot, $nodePath, $cliPath, $helperPath, $request, $requestText)
        $runtime = Join-Path $runtimeRoot $candidate.AccountKey
        $authPath = $null
        $process = $null
        $secrets = @($candidate.Account.id_token, $candidate.Account.access_token, $candidate.Account.refresh_token,
            $candidate.Account.account_id, $candidate.Account.email, $candidate.AccountKey, $candidate.SourcePath, $runtime)
        try {
            Remove-CockpitRuntimeAuthFiles -RuntimeDirectory $runtime
            $authPath = New-CockpitBridgeAuthFile -Account $candidate.Account -RuntimeDirectory $runtime
            $secrets += $authPath
            $info = New-Object Diagnostics.ProcessStartInfo
            $info.FileName = $nodePath
            $info.Arguments = (@($helperPath, $cliPath) | ForEach-Object { ConvertTo-CockpitProcessArgument -Argument $_ }) -join ' '
            $references = @()
            if ($request.name -eq 'generate_image') { $references = @($request.arguments.references | Where-Object { $null -ne $_ }) }
            if ($request.name -eq 'chat') { $references = @($request.arguments.attachments | Where-Object { $null -ne $_ }) }
            $info.WorkingDirectory = Get-CockpitBridgeWorkingDirectory -BridgeCliPath $cliPath -Reference $references
            $info.UseShellExecute = $false
            $info.CreateNoWindow = $true
            $info.RedirectStandardInput = $true
            $info.RedirectStandardOutput = $true
            $info.RedirectStandardError = $true
            $info.StandardOutputEncoding = New-Object Text.UTF8Encoding($false)
            $info.StandardErrorEncoding = New-Object Text.UTF8Encoding($false)
            $info.EnvironmentVariables['CHATGPT_BRIDGE_AUTH_FILE'] = $authPath
            $process = New-Object Diagnostics.Process
            $process.StartInfo = $info
            if (-not $process.Start()) { throw 'Pool bridge did not start.' }
            $stdoutTask = $process.StandardOutput.ReadToEndAsync()
            $stderrTask = $process.StandardError.ReadToEndAsync()
            $requestBytes = [Text.Encoding]::UTF8.GetBytes($requestText)
            $process.StandardInput.BaseStream.Write($requestBytes, 0, $requestBytes.Length)
            $process.StandardInput.Close()
            $process.WaitForExit()
            $stdout = $stdoutTask.GetAwaiter().GetResult()
            $null = $stderrTask.GetAwaiter().GetResult()
            $refreshed = Read-CockpitBridgeAuth -Path $authPath
            $secrets += @($refreshed.id_token, $refreshed.access_token, $refreshed.refresh_token, $refreshed.account_id)
            $null = Update-CockpitAccountEntryFromBridgeAuth -SourcePath $candidate.SourcePath -AccountKey $candidate.AccountKey -OriginalFingerprint $candidate.OriginalFingerprint -BridgeAuthPath $authPath
            if ($process.ExitCode -ne 0) { throw 'Pool bridge client failed.' }
            $parsed = $stdout | ConvertFrom-Json -ErrorAction Stop
            if ($null -eq $parsed.content) { throw 'Pool bridge returned an invalid tool response.' }
            return Protect-CockpitDiagnosticText -Text $stdout -SecretValues $secrets
        }
        catch {
            $safeError = Protect-CockpitDiagnosticText -Text $_.Exception.Message -SecretValues $secrets
            return ConvertTo-Json -Depth 6 -Compress -InputObject @{
                isError = $true
                content = @(@{ type = 'text'; text = $safeError })
            }
        }
        finally {
            if ($null -ne $process) { $process.Dispose() }
            if ($authPath -and [IO.File]::Exists($authPath)) { Remove-CockpitBridgeAuthFile -Path $authPath }
        }
    } $lease.Candidate $RuntimeRoot $NodePath $BridgeCliPath (Join-Path $PSScriptRoot 'pool-tool-client.mjs') $request $requestText
    [Console]::Out.WriteLine($resultText)
}
catch {
    # No raw source parsing errors, file names or credentials leave this entry point.
    [Console]::Out.WriteLine((ConvertTo-Json -Depth 5 -Compress -InputObject @{
        isError = $true
        content = @(@{ type = 'text'; text = 'Account pool request failed before execution. Check pool format, shared bridge paths, output path and account availability.' })
    }))
}
finally {
    if ($null -ne $lease) {
        & $poolModule { param($held) Exit-CockpitPoolCandidate -Lease $held } $lease
    }
    if ($null -ne $outputLease) {
        Exit-CockpitImageOutputLease -Lease $outputLease
    }
}
