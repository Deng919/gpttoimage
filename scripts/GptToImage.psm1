$script:GptToImageBeginMarker = '# >>> gpttoimage managed block >>>'
$script:GptToImageEndMarker = '# <<< gpttoimage managed block <<<'

function ConvertTo-GptToImageTomlString {
    param(
        [Parameter(Mandatory)][string]$Value
    )

    $builder = New-Object System.Text.StringBuilder
    foreach ($character in $Value.ToCharArray()) {
        $codePoint = [int]$character
        if ($codePoint -eq 0x08) { [void]$builder.Append('\b'); continue }
        if ($codePoint -eq 0x09) { [void]$builder.Append('\t'); continue }
        if ($codePoint -eq 0x0A) { [void]$builder.Append('\n'); continue }
        if ($codePoint -eq 0x0C) { [void]$builder.Append('\f'); continue }
        if ($codePoint -eq 0x0D) { [void]$builder.Append('\r'); continue }
        if ($codePoint -eq 0x22) { [void]$builder.Append('\"'); continue }
        if ($codePoint -eq 0x5C) { [void]$builder.Append('\\'); continue }

        if (($codePoint -ge 0x00 -and $codePoint -le 0x1F) -or $codePoint -eq 0x7F) {
            [void]$builder.Append(('\u{0:X4}' -f $codePoint))
            continue
        }

        [void]$builder.Append($character)
    }

    return $builder.ToString()
}

function ConvertTo-GptToImageLf {
    param(
        [AllowEmptyString()][string]$Text
    )

    return $Text.Replace("`r`n", "`n").Replace("`r", "`n")
}

function Get-GptToImageManagedBlockMatch {
    param(
        [AllowEmptyString()][string]$ConfigText
    )

    $beginLinePattern = '(?m)^' + [regex]::Escape($script:GptToImageBeginMarker) + '$'
    $endLinePattern = '(?m)^' + [regex]::Escape($script:GptToImageEndMarker) + '$'
    $beginCount = [regex]::Matches($ConfigText, $beginLinePattern).Count
    $endCount = [regex]::Matches($ConfigText, $endLinePattern).Count

    if ($beginCount -gt 1 -or $endCount -gt 1) {
        throw 'Codex config contains multiple gpttoimage managed blocks.'
    }
    if ($beginCount -ne $endCount) {
        throw 'Codex config contains malformed gpttoimage managed block markers.'
    }
    if ($beginCount -eq 0) {
        return $null
    }

    $blockPattern = '(?ms)^' + [regex]::Escape($script:GptToImageBeginMarker) + '$\n.*?^' + [regex]::Escape($script:GptToImageEndMarker) + '$(?:\n|$)'
    $matches = [regex]::Matches($ConfigText, $blockPattern)
    if ($matches.Count -ne 1) {
        throw 'Codex config contains malformed gpttoimage managed block markers.'
    }

    return $matches[0]
}

function New-GptToImageManagedBlock {
    param(
        [Parameter(Mandatory)][string]$NodePath,
        [Parameter(Mandatory)][string]$ProxyPath,
        [Parameter(Mandatory)][string]$CliPath,
        [string]$PoolRunnerPath,
        [string]$AccountDirectory,
        [string]$RuntimeRoot
    )

    $node = ConvertTo-GptToImageTomlString -Value $NodePath
    $proxy = ConvertTo-GptToImageTomlString -Value $ProxyPath
    $cli = ConvertTo-GptToImageTomlString -Value $CliPath
    $arguments = @($proxy, '--cli', $cli)
    if (-not [string]::IsNullOrWhiteSpace($PoolRunnerPath)) {
        $arguments += @('--pool-runner', (ConvertTo-GptToImageTomlString -Value $PoolRunnerPath))
    }
    if (-not [string]::IsNullOrWhiteSpace($AccountDirectory)) {
        $arguments += @('--account-directory', (ConvertTo-GptToImageTomlString -Value $AccountDirectory))
    }
    if (-not [string]::IsNullOrWhiteSpace($RuntimeRoot)) {
        $arguments += @('--runtime-root', (ConvertTo-GptToImageTomlString -Value $RuntimeRoot))
    }
    $tomlArguments = @($arguments | ForEach-Object { '"{0}"' -f $_ }) -join ', '

    return @(
        $script:GptToImageBeginMarker
        '[mcp_servers.chatgpt_bridge]'
        "command = `"$node`""
        "args = [$tomlArguments]"
        'startup_timeout_sec = 30'
        'tool_timeout_sec = 300'
        $script:GptToImageEndMarker
    ) -join "`n"
}

function Set-GptToImageManagedBlock {
    param(
        [AllowEmptyString()][string]$ConfigText,
        [Parameter(Mandatory)][string]$ManagedBlock
    )

    $normalizedConfig = ConvertTo-GptToImageLf -Text $ConfigText
    $normalizedBlock = (ConvertTo-GptToImageLf -Text $ManagedBlock).Trim("`n")
    $managedMatch = Get-GptToImageManagedBlockMatch -ConfigText $normalizedConfig

    if ($null -eq $managedMatch) {
        $withoutManaged = $normalizedConfig
    }
    else {
        $withoutManaged = $normalizedConfig.Remove($managedMatch.Index, $managedMatch.Length)
    }

    if ($withoutManaged -match '(?m)^[ \t]*\[mcp_servers\.chatgpt_bridge\][ \t]*(?:#[^\n]*)?$') {
        throw 'Codex config contains an unmanaged [mcp_servers.chatgpt_bridge] section.'
    }

    $base = $withoutManaged.TrimEnd("`n")
    if ($base.Length -eq 0) {
        return "$normalizedBlock`n"
    }

    return "$base`n`n$normalizedBlock`n"
}

function Remove-GptToImageManagedBlock {
    param(
        [AllowEmptyString()][string]$ConfigText
    )

    $normalizedConfig = ConvertTo-GptToImageLf -Text $ConfigText
    $managedMatch = Get-GptToImageManagedBlockMatch -ConfigText $normalizedConfig

    if ($null -eq $managedMatch) {
        $withoutManaged = $normalizedConfig
    }
    else {
        $withoutManaged = $normalizedConfig.Remove($managedMatch.Index, $managedMatch.Length)
    }

    return $withoutManaged.TrimEnd("`n") + "`n"
}

function New-GptToImageBridgeManifest {
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$')]
        [string]$Version
    )

    $manifest = [ordered]@{
        name = 'gpttoimage-runtime'
        private = $true
        dependencies = [ordered]@{
            'chatgpt-bridge' = $Version
        }
    }

    return $manifest | ConvertTo-Json -Depth 4
}

function Write-GptToImageUtf8NoBom {
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyString()][string]$Content
    )

    $parent = Split-Path -Parent $Path
    if (-not [string]::IsNullOrWhiteSpace($parent)) {
        [void][IO.Directory]::CreateDirectory($parent)
    }

    [IO.File]::WriteAllText($Path, $Content, (New-Object Text.UTF8Encoding($false)))
}

function Backup-GptToImageFile {
    param(
        [Parameter(Mandatory)][string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $null
    }

    $source = (Get-Item -LiteralPath $Path -ErrorAction Stop).FullName
    $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
    $backup = "$source.gpttoimage-$timestamp.bak"
    Copy-Item -LiteralPath $source -Destination $backup -ErrorAction Stop
    return $backup
}

function Resolve-GptToImageExecutable {
    param(
        [Parameter(Mandatory)][string]$Name
    )

    $command = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $command) {
        throw "Required executable not found: $Name"
    }

    return $command.Source
}

function Invoke-GptToImageProcess {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string]$WorkingDirectory
    )

    $pushedLocation = $false
    try {
        if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
            Push-Location -LiteralPath $WorkingDirectory -ErrorAction Stop
            $pushedLocation = $true
        }

        $output = & $FilePath @ArgumentList
        $exitCode = $LASTEXITCODE
    }
    finally {
        if ($pushedLocation) {
            Pop-Location
        }
    }

    if ($exitCode -ne 0) {
        throw "Process failed with exit code ${exitCode}: $FilePath $($ArgumentList -join ' ')"
    }

    return $output
}

Export-ModuleMember -Function @(
    'New-GptToImageManagedBlock'
    'Set-GptToImageManagedBlock'
    'Remove-GptToImageManagedBlock'
    'New-GptToImageBridgeManifest'
    'Write-GptToImageUtf8NoBom'
    'Backup-GptToImageFile'
    'Resolve-GptToImageExecutable'
    'Invoke-GptToImageProcess'
)
