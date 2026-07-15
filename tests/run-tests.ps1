$ErrorActionPreference = 'Stop'

$script:Passed = 0
$script:Failed = 0

function Assert-Equal {
    param(
        [Parameter(Mandatory, Position = 0)]$Expected,
        [Parameter(Mandatory, Position = 1)]$Actual,
        [Parameter(Mandatory, Position = 2)][string]$Message
    )

    if ($Expected -cne $Actual) {
        throw "$Message`nExpected: <$Expected>`nActual:   <$Actual>"
    }
}

function Assert-True {
    param(
        [Parameter(Mandatory, Position = 0)][bool]$Condition,
        [Parameter(Mandatory, Position = 1)][string]$Message
    )

    if (-not $Condition) {
        throw $Message
    }
}

function Assert-Throws {
    param(
        [Parameter(Mandatory, Position = 0)][scriptblock]$Action,
        [Parameter(Mandatory, Position = 1)][string]$Message
    )

    $threw = $false
    try {
        & $Action
    }
    catch {
        $threw = $true
    }

    if (-not $threw) {
        throw $Message
    }
}

function Invoke-Test {
    param(
        [Parameter(Mandatory, Position = 0)][string]$Name,
        [Parameter(Mandatory, Position = 1)][scriptblock]$Test
    )

    try {
        & $Test
        $script:Passed++
        Write-Host "PASS: $Name"
    }
    catch {
        $script:Failed++
        Write-Host "FAIL: $Name"
        Write-Host "  $($_.Exception.Message)"
    }
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $repoRoot 'scripts\GptToImage.psm1'

try {
    Import-Module $modulePath -Force -ErrorAction Stop
}
catch {
    Write-Host 'FAIL: import scripts/GptToImage.psm1'
    Write-Host "  $($_.Exception.Message)"
    Write-Host 'Summary: 0 passed, 1 failed'
    exit 1
}

$beginMarker = '# >>> gpttoimage managed block >>>'
$endMarker = '# <<< gpttoimage managed block <<<'

Invoke-Test 'New managed block is exact and TOML-escapes Windows paths' {
    $block = New-GptToImageManagedBlock `
        -NodePath 'C:\Program Files\nodejs\node.exe' `
        -CliPath 'D:\AI 项目\node_modules\chatgpt-bridge\dist\cli.js'
    $intendedChinese = ([string][char]0x9879) + ([string][char]0x76EE)

    $expected = @'
# >>> gpttoimage managed block >>>
[mcp_servers.chatgpt_bridge]
command = "C:\\Program Files\\nodejs\\node.exe"
args = ["D:\\AI 项目\\node_modules\\chatgpt-bridge\\dist\\cli.js", "mcp"]
startup_timeout_sec = 30
tool_timeout_sec = 300
# <<< gpttoimage managed block <<<
'@.Trim()

    Assert-Equal $expected $block 'managed block text must match exactly'
    Assert-True ($block.Contains($intendedChinese)) 'parsed path must contain U+9879 U+76EE'
    Assert-Equal 1 ([regex]::Matches($block, [regex]::Escape($beginMarker)).Count) 'one begin marker expected'
    Assert-Equal 1 ([regex]::Matches($block, [regex]::Escape($endMarker)).Count) 'one end marker expected'
}

Invoke-Test 'New managed block escapes a double quote in a Chinese path' {
    $block = New-GptToImageManagedBlock `
        -NodePath 'C:\Program Files\node"special\node.exe' `
        -CliPath 'D:\AI 项目\chatgpt-bridge\cli.js'

    Assert-True ($block.Contains('command = "C:\\Program Files\\node\"special\\node.exe"')) 'double quotes and backslashes must be TOML escaped'
    Assert-True ($block.Contains('D:\\AI 项目\\chatgpt-bridge\\cli.js')) 'Chinese path text must be preserved'
}

Invoke-Test 'New managed block TOML-escapes all prohibited control characters' {
    $nodePath = 'C:\prefix' +
        ([char]0x08) + ([char]0x09) + ([char]0x0A) + ([char]0x0C) + ([char]0x0D) +
        ([char]0x00) + ([char]0x01) + ([char]0x0B) + ([char]0x1F) + ([char]0x7F) +
        '"\node.exe'
    $block = New-GptToImageManagedBlock -NodePath $nodePath -CliPath 'D:\bridge\cli.js'
    $commandLine = $block -split "`n" | Where-Object { $_ -like 'command = *' }

    Assert-Equal 'command = "C:\\prefix\b\t\n\f\r\u0000\u0001\u000B\u001F\u007F\"\\node.exe"' $commandLine 'TOML basic strings must escape short and Unicode control characters'
}

Invoke-Test 'Set adds exactly one managed block to empty config' {
    $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -CliPath 'D:\bridge\cli.js'
    $actual = Set-GptToImageManagedBlock -ConfigText '' -ManagedBlock $block

    Assert-Equal "$block`n" $actual 'empty config must contain only the managed block and one final LF'
    Assert-Equal 1 ([regex]::Matches($actual, [regex]::Escape($beginMarker)).Count) 'one managed block expected'
}

Invoke-Test 'Set preserves unrelated nonempty config' {
    $config = "[features]`nnode_repl = true`n`n[mcp_servers.anysearch]`ncommand = 'search'`n"
    $block = New-GptToImageManagedBlock -NodePath 'C:\Program Files\nodejs\node.exe' -CliPath 'D:\AI 项目\bridge\cli.js'
    $actual = Set-GptToImageManagedBlock -ConfigText $config -ManagedBlock $block

    Assert-True ($actual.Contains("[features]`nnode_repl = true")) 'features section must remain'
    Assert-True ($actual.Contains("[mcp_servers.anysearch]`ncommand = 'search'")) 'other MCP sections must remain'
    Assert-Equal 1 ([regex]::Matches($actual, [regex]::Escape($beginMarker)).Count) 'one managed block expected'
}

Invoke-Test 'Set replaces an existing managed block idempotently' {
    $oldBlock = New-GptToImageManagedBlock -NodePath 'C:\Program Files\nodejs\node.exe' -CliPath 'D:\Old 项目\bridge\cli.js'
    $newBlock = New-GptToImageManagedBlock -NodePath 'C:\Program Files\nodejs\node.exe' -CliPath 'E:\New 项目\bridge\cli.js'
    $initial = Set-GptToImageManagedBlock -ConfigText "[features]`nnode_repl = true`n" -ManagedBlock $oldBlock
    $updated = Set-GptToImageManagedBlock -ConfigText $initial -ManagedBlock $newBlock
    $reapplied = Set-GptToImageManagedBlock -ConfigText $updated -ManagedBlock $newBlock

    Assert-Equal $updated $reapplied 'reapplying the same block must be deterministic'
    Assert-Equal 1 ([regex]::Matches($updated, [regex]::Escape($beginMarker)).Count) 'repeat update must retain one block'
    Assert-True ($updated.Contains('E:\\New 项目')) 'new install path must appear'
    Assert-True (-not $updated.Contains('D:\\Old 项目')) 'old install path must be absent'
}

Invoke-Test 'Remove deletes only the managed block' {
    $config = "[features]`nnode_repl = true`n`n[mcp_servers.anysearch]`ncommand = 'search'`n"
    $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -CliPath 'D:\bridge\cli.js'
    $withBlock = Set-GptToImageManagedBlock -ConfigText $config -ManagedBlock $block
    $removed = Remove-GptToImageManagedBlock -ConfigText $withBlock

    Assert-True (-not $removed.Contains('gpttoimage managed block')) 'managed markers must be removed'
    Assert-True ($removed.Contains('[features]')) 'features section must remain'
    Assert-True ($removed.Contains('[mcp_servers.anysearch]')) 'other MCP section must remain'
    Assert-True ($removed.EndsWith("`n")) 'result must end in LF'
    Assert-True (-not $removed.EndsWith("`n`n")) 'result must end in exactly one LF'
}

Invoke-Test 'Set rejects an unmanaged same-name section outside a valid block' {
    $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -CliPath 'D:\bridge\cli.js'
    $config = "$block`n`n[features]`nnode_repl = true`n`n[mcp_servers.chatgpt_bridge]`ncommand = 'other'`n"

    Assert-Throws {
        Set-GptToImageManagedBlock -ConfigText $config -ManagedBlock $block
    } 'unmanaged same-name section must be rejected even when a managed block exists'
}

Invoke-Test 'Set rejects commented unmanaged table headers with surrounding whitespace' {
    $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -CliPath 'D:\bridge\cli.js'

    Assert-Throws {
        Set-GptToImageManagedBlock -ConfigText "[mcp_servers.chatgpt_bridge] # user-owned`ncommand = 'other'`n" -ManagedBlock $block
    } 'trailing TOML comments must not hide an unmanaged same-name section'
    Assert-Throws {
        Set-GptToImageManagedBlock -ConfigText " `t[mcp_servers.chatgpt_bridge] `t # user-owned`ncommand = 'other'`n" -ManagedBlock $block
    } 'surrounding spaces and tabs must not hide an unmanaged same-name section'
}

Invoke-Test 'Set and Remove reject multiple managed blocks' {
    $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -CliPath 'D:\bridge\cli.js'
    $config = "$block`n`n[features]`nnode_repl = true`n`n$block`n"

    Assert-Throws {
        Set-GptToImageManagedBlock -ConfigText $config -ManagedBlock $block
    } 'Set must reject multiple managed blocks'
    Assert-Throws {
        Remove-GptToImageManagedBlock -ConfigText $config
    } 'Remove must reject multiple managed blocks'
}

Invoke-Test 'Set normalizes CRLF and LF deterministically' {
    $block = New-GptToImageManagedBlock -NodePath 'C:\Program Files\nodejs\node.exe' -CliPath 'D:\AI 项目\bridge\cli.js'
    $lf = "[features]`nnode_repl = true`n"
    $crlf = $lf.Replace("`n", "`r`n")
    $fromLf = Set-GptToImageManagedBlock -ConfigText $lf -ManagedBlock $block
    $fromCrlf = Set-GptToImageManagedBlock -ConfigText $crlf -ManagedBlock $block.Replace("`n", "`r`n")

    Assert-Equal $fromLf $fromCrlf 'CRLF and LF input must produce identical output'
    Assert-True (-not $fromCrlf.Contains("`r")) 'output must use LF only'
    Assert-True ($fromCrlf.EndsWith("`n")) 'output must end in LF'
    Assert-True (-not $fromCrlf.EndsWith("`n`n")) 'output must end in exactly one LF'
}

Invoke-Test 'Remove normalizes CRLF and ends in exactly one LF' {
    $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -CliPath 'D:\bridge\cli.js'
    $lf = "[features]`nnode_repl = true`n`n$block`n"
    $crlf = $lf.Replace("`n", "`r`n")
    $removed = Remove-GptToImageManagedBlock -ConfigText $crlf

    Assert-Equal "[features]`nnode_repl = true`n" $removed 'Remove must preserve adjacent config and normalize line endings'
}

Invoke-Test 'Set and Remove reject malformed marker pairs' {
    $block = New-GptToImageManagedBlock -NodePath 'C:\node.exe' -CliPath 'D:\bridge\cli.js'
    $missingEnd = "$beginMarker`n[mcp_servers.chatgpt_bridge]`ncommand = 'broken'`n"
    $loneEnd = "[features]`nnode_repl = true`n$endMarker`n"

    Assert-Throws {
        Set-GptToImageManagedBlock -ConfigText $missingEnd -ManagedBlock $block
    } 'Set must reject a missing end marker'
    Assert-Throws {
        Remove-GptToImageManagedBlock -ConfigText $missingEnd
    } 'Remove must reject a missing end marker'
    Assert-Throws {
        Set-GptToImageManagedBlock -ConfigText $loneEnd -ManagedBlock $block
    } 'Set must reject a lone end marker'
    Assert-Throws {
        Remove-GptToImageManagedBlock -ConfigText $loneEnd
    } 'Remove must reject a lone end marker'
}

Write-Host "Summary: $script:Passed passed, $script:Failed failed"
if ($script:Failed -gt 0) {
    exit 1
}
exit 0
