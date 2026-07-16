$ErrorActionPreference = 'Stop'

$script:Passed = 0
$script:Failed = 0

function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    if ($Expected -cne $Actual) { throw $Message }
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-ThrowsLike {
    param([scriptblock]$Action, [string]$Pattern, [string]$Message)

    try {
        & $Action
    }
    catch {
        if ($_.Exception.Message -notlike $Pattern) {
            throw "$Message (unexpected safe error text)"
        }
        return
    }
    throw $Message
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Test)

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

function ConvertTo-TestBase64Url {
    param([string]$Text)

    return [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function New-FakeJwt {
    param([hashtable]$Claims)

    $header = ConvertTo-TestBase64Url -Text '{"alg":"none","typ":"JWT"}'
    $payloadJson = $Claims | ConvertTo-Json -Depth 8 -Compress
    $payload = ConvertTo-TestBase64Url -Text $payloadJson
    return "$header.$payload.fake-signature"
}

function New-FakeCockpitAccount {
    param(
        [string]$AccountId = 'acct_test_only',
        [string]$AccessAccountId = 'acct_test_only'
    )

    $now = [DateTimeOffset]::UtcNow
    return [ordered]@{
        id_token = New-FakeJwt -Claims @{ exp = $now.AddHours(-2).ToUnixTimeSeconds() }
        access_token = New-FakeJwt -Claims @{
            exp = $now.AddHours(1).ToUnixTimeSeconds()
            'https://api.openai.com/auth' = @{ chatgpt_account_id = $AccessAccountId }
        }
        refresh_token = 'fake-refresh-token'
        account_id = $AccountId
        last_refresh = $now.ToString('o')
        email = 'fake@example.invalid'
        type = 'chatgpt'
        expired = $false
        preserved_metadata = 'keep-this'
    }
}

function Write-TestJson {
    param([string]$Path, $Value)

    [IO.File]::WriteAllText(
        $Path,
        (ConvertTo-Json -InputObject $Value -Depth 10),
        (New-Object Text.UTF8Encoding($false))
    )
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $repoRoot 'scripts\CockpitImage.psm1'

Invoke-Test 'Cockpit module imports' {
    Import-Module $modulePath -Force -ErrorAction Stop
}

if (Get-Module -Name CockpitImage) {
    Invoke-Test 'Valid one-account Cockpit array is parsed without requiring a fresh id token' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-parse-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $path = Join-Path $root 'codexID.txt'
            Write-TestJson -Path $path -Value @((New-FakeCockpitAccount))

            $result = Read-CockpitAccount -Path $path

            Assert-Equal 1 @($result.Document).Count 'document must contain exactly one account'
            Assert-Equal 'acct_test_only' $result.Account.account_id 'validated account must be returned'
            Assert-True ($result.RawBytes.Length -gt 0) 'raw bytes must be retained for compare-before-write'
            Assert-True ($result.RawHash -match '^[0-9A-F]{64}$') 'raw SHA-256 must be uppercase hexadecimal'
            Assert-True ($result.AccessExpiryUtc -gt [DateTimeOffset]::UtcNow) 'access expiry must be decoded'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Malformed JSON is rejected with no credential text' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-json-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $path = Join-Path $root 'codexID.txt'
            [IO.File]::WriteAllText($path, '[{"access_token":"secret-test-value"}', (New-Object Text.UTF8Encoding($false)))

            Assert-ThrowsLike { Read-CockpitAccount -Path $path } '*valid JSON*' 'malformed JSON must fail safely'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Zero and multiple Cockpit accounts are rejected' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-count-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $path = Join-Path $root 'codexID.txt'
            Write-TestJson -Path $path -Value @()
            Assert-ThrowsLike { Read-CockpitAccount -Path $path } '*exactly one account*' 'empty array must fail'

            Write-TestJson -Path $path -Value @((New-FakeCockpitAccount), (New-FakeCockpitAccount))
            Assert-ThrowsLike { Read-CockpitAccount -Path $path } '*exactly one account*' 'multiple accounts must fail'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Missing and empty required fields are rejected by field name' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-fields-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $path = Join-Path $root 'codexID.txt'
            $missing = New-FakeCockpitAccount
            $missing.Remove('refresh_token')
            Write-TestJson -Path $path -Value @($missing)
            Assert-ThrowsLike { Read-CockpitAccount -Path $path } '*refresh_token*' 'missing refresh token must fail'

            $empty = New-FakeCockpitAccount
            $empty.account_id = '   '
            Write-TestJson -Path $path -Value @($empty)
            Assert-ThrowsLike { Read-CockpitAccount -Path $path } '*account_id*' 'empty account id must fail'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Malformed JWT and missing numeric access expiry are rejected' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-jwt-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $path = Join-Path $root 'codexID.txt'
            $bad = New-FakeCockpitAccount
            $bad.id_token = 'not-a-jwt'
            Write-TestJson -Path $path -Value @($bad)
            Assert-ThrowsLike { Read-CockpitAccount -Path $path } '*id_token*JWT*' 'malformed id token must fail'

            $noExpiry = New-FakeCockpitAccount
            $noExpiry.access_token = New-FakeJwt -Claims @{
                'https://api.openai.com/auth' = @{ chatgpt_account_id = 'acct_test_only' }
            }
            Write-TestJson -Path $path -Value @($noExpiry)
            Assert-ThrowsLike { Read-CockpitAccount -Path $path } '*access_token*exp*' 'access token without expiry must fail'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Access-token account mismatch is rejected' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-account-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $path = Join-Path $root 'codexID.txt'
            Write-TestJson -Path $path -Value @((New-FakeCockpitAccount -AccessAccountId 'acct_other_test'))

            Assert-ThrowsLike { Read-CockpitAccount -Path $path } '*does not match*' 'account mismatch must fail'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }
}

Write-Host "Summary: $($script:Passed) passed, $($script:Failed) failed"
if ($script:Failed -gt 0) { exit 1 }
exit 0
