$script:GptToImageBeginMarker = '# >>> gpttoimage managed block >>>'
$script:GptToImageEndMarker = '# <<< gpttoimage managed block <<<'

function ConvertTo-GptToImageTomlString {
    param(
        [Parameter(Mandatory)][string]$Value
    )

    return $Value.Replace('\', '\\').Replace('"', '\"').Replace("`r", '\r').Replace("`n", '\n')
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
        [Parameter(Mandatory)][string]$CliPath
    )

    $node = ConvertTo-GptToImageTomlString -Value $NodePath
    $cli = ConvertTo-GptToImageTomlString -Value $CliPath

    return @(
        $script:GptToImageBeginMarker
        '[mcp_servers.chatgpt_bridge]'
        "command = `"$node`""
        "args = [`"$cli`", `"mcp`"]"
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

    if ($withoutManaged -match '(?m)^[ \t]*\[mcp_servers\.chatgpt_bridge\][ \t]*$') {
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

Export-ModuleMember -Function @(
    'New-GptToImageManagedBlock'
    'Set-GptToImageManagedBlock'
    'Remove-GptToImageManagedBlock'
)
