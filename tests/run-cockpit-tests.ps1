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

    Invoke-Test 'Temporary bridge auth has the exact shape and a current-user-only ACL' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-auth-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $account = (ConvertTo-Json -InputObject (New-FakeCockpitAccount) -Depth 10) | ConvertFrom-Json

            $authPath = New-CockpitBridgeAuthFile -Account $account -RuntimeDirectory $root
            $auth = [IO.File]::ReadAllText($authPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
            $bytes = [IO.File]::ReadAllBytes($authPath)
            $acl = Get-Acl -LiteralPath $authPath
            $currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent().Name
            $allowRules = @($acl.Access | Where-Object { $_.AccessControlType -eq 'Allow' })

            Assert-Equal 'chatgpt' $auth.auth_mode 'bridge auth mode must be chatgpt'
            Assert-Equal $account.id_token $auth.tokens.id_token 'id token must be nested under tokens'
            Assert-Equal $account.access_token $auth.tokens.access_token 'access token must be nested under tokens'
            Assert-Equal $account.refresh_token $auth.tokens.refresh_token 'refresh token must be nested under tokens'
            Assert-Equal $account.account_id $auth.tokens.account_id 'account id must be nested under tokens'
            Assert-Equal $account.last_refresh $auth.last_refresh 'last refresh must be preserved'
            Assert-True ($bytes.Length -gt 3) 'temporary auth must contain data'
            Assert-True (-not ($bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191)) 'temporary auth must be UTF-8 without BOM'
            Assert-True $acl.AreAccessRulesProtected 'temporary auth must disable inherited access rules'
            Assert-Equal 1 $allowRules.Count 'temporary auth must have one allow rule'
            Assert-Equal $currentIdentity $allowRules[0].IdentityReference.Value 'temporary auth must grant only the current identity'
            Assert-True (($allowRules[0].FileSystemRights -band [Security.AccessControl.FileSystemRights]::FullControl) -eq [Security.AccessControl.FileSystemRights]::FullControl) 'current identity must have full control'
        }
        finally {
            if ($authPath) { Remove-CockpitBridgeAuthFile -Path $authPath }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Runtime auth filenames are unique and cleanup removes only managed auth files' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-clean-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $account = (ConvertTo-Json -InputObject (New-FakeCockpitAccount) -Depth 10) | ConvertFrom-Json
            $unrelated = Join-Path $root 'keep.txt'
            [IO.File]::WriteAllText($unrelated, 'keep')

            $first = New-CockpitBridgeAuthFile -Account $account -RuntimeDirectory $root
            $second = New-CockpitBridgeAuthFile -Account $account -RuntimeDirectory $root
            Assert-True ($first -cne $second) 'runtime auth filenames must be unique'
            Assert-True (Test-Path -LiteralPath $first -PathType Leaf) 'first auth must exist'
            Assert-True (Test-Path -LiteralPath $second -PathType Leaf) 'second auth must exist'

            Remove-CockpitRuntimeAuthFiles -RuntimeDirectory $root
            Assert-Equal 0 @(Get-ChildItem -LiteralPath $root -Filter 'auth-*.json' -File).Count 'managed auth files must be removed'
            Assert-True (Test-Path -LiteralPath $unrelated -PathType Leaf) 'unrelated runtime files must remain'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Single runtime auth cleanup is idempotent' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-remove-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $account = (ConvertTo-Json -InputObject (New-FakeCockpitAccount) -Depth 10) | ConvertFrom-Json
            $authPath = New-CockpitBridgeAuthFile -Account $account -RuntimeDirectory $root

            Remove-CockpitBridgeAuthFile -Path $authPath
            Remove-CockpitBridgeAuthFile -Path $authPath
            Assert-True (-not (Test-Path -LiteralPath $authPath)) 'auth file must remain absent after repeated cleanup'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Unchanged bridge auth does not rewrite the Cockpit file' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-unchanged-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $cockpitPath = Join-Path $root 'codexID.txt'
            Write-TestJson -Path $cockpitPath -Value @((New-FakeCockpitAccount))
            $source = Read-CockpitAccount -Path $cockpitPath
            $authPath = New-CockpitBridgeAuthFile -Account $source.Account -RuntimeDirectory (Join-Path $root 'runtime')

            $result = Update-CockpitAccountFromBridgeAuth `
                -CockpitPath $cockpitPath `
                -OriginalHash $source.RawHash `
                -OriginalDocument $source.Document `
                -BridgeAuthPath $authPath

            Assert-Equal 'Unchanged' $result.Status 'unchanged bridge auth must not rewrite Cockpit source'
            Assert-Equal $source.RawHash (Read-CockpitAccount -Path $cockpitPath).RawHash 'unchanged source bytes must remain exact'
        }
        finally {
            if ($authPath) { Remove-CockpitBridgeAuthFile -Path $authPath }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Rotated bridge auth is written atomically while preserving Cockpit metadata' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-rotate-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $cockpitPath = Join-Path $root 'codexID.txt'
            Write-TestJson -Path $cockpitPath -Value @((New-FakeCockpitAccount))
            $source = Read-CockpitAccount -Path $cockpitPath
            $authPath = New-CockpitBridgeAuthFile -Account $source.Account -RuntimeDirectory (Join-Path $root 'runtime')
            $rotated = [ordered]@{
                auth_mode = 'chatgpt'
                tokens = [ordered]@{
                    id_token = New-FakeJwt -Claims @{ exp = [DateTimeOffset]::UtcNow.AddHours(2).ToUnixTimeSeconds() }
                    access_token = New-FakeJwt -Claims @{
                        exp = [DateTimeOffset]::UtcNow.AddHours(2).ToUnixTimeSeconds()
                        'https://api.openai.com/auth' = @{ chatgpt_account_id = 'acct_test_only' }
                    }
                    refresh_token = 'fake-rotated-refresh-token'
                    account_id = 'acct_test_only'
                }
                last_refresh = [DateTimeOffset]::UtcNow.AddMinutes(1).ToString('o')
            }
            Write-TestJson -Path $authPath -Value $rotated

            $result = Update-CockpitAccountFromBridgeAuth `
                -CockpitPath $cockpitPath `
                -OriginalHash $source.RawHash `
                -OriginalDocument $source.Document `
                -BridgeAuthPath $authPath
            $updated = Read-CockpitAccount -Path $cockpitPath
            $bytes = [IO.File]::ReadAllBytes($cockpitPath)

            Assert-Equal 'Updated' $result.Status 'rotated bridge auth must update Cockpit source'
            Assert-Equal 'fake-rotated-refresh-token' $updated.Account.refresh_token 'rotated refresh token must be retained'
            Assert-Equal $rotated.tokens.id_token $updated.Account.id_token 'rotated id token must be retained'
            Assert-Equal $rotated.tokens.access_token $updated.Account.access_token 'rotated access token must be retained'
            Assert-Equal $rotated.last_refresh $updated.Account.last_refresh 'rotated refresh timestamp must be retained'
            Assert-Equal 'fake@example.invalid' $updated.Account.email 'email metadata must be preserved'
            Assert-Equal 'chatgpt' $updated.Account.type 'type metadata must be preserved'
            Assert-Equal 'keep-this' $updated.Account.preserved_metadata 'unknown metadata must be preserved'
            Assert-Equal 1 @($updated.Document).Count 'Cockpit one-element array shape must be preserved'
            Assert-True (-not ($bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191)) 'updated Cockpit file must be UTF-8 without BOM'
            Assert-Equal 0 @(Get-ChildItem -LiteralPath $root -Filter '*.cockpit-write-*.tmp' -File).Count 'atomic update temp file must not remain'
        }
        finally {
            if ($authPath) { Remove-CockpitBridgeAuthFile -Path $authPath }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Refresh write-back skips a Cockpit file replaced during generation' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-replaced-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $cockpitPath = Join-Path $root 'codexID.txt'
            Write-TestJson -Path $cockpitPath -Value @((New-FakeCockpitAccount))
            $source = Read-CockpitAccount -Path $cockpitPath
            $authPath = New-CockpitBridgeAuthFile -Account $source.Account -RuntimeDirectory (Join-Path $root 'runtime')

            $auth = [IO.File]::ReadAllText($authPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
            $auth.tokens.refresh_token = 'fake-rotated-old-account-token'
            $auth.last_refresh = [DateTimeOffset]::UtcNow.AddMinutes(1).ToString('o')
            Write-TestJson -Path $authPath -Value $auth

            Write-TestJson -Path $cockpitPath -Value @((New-FakeCockpitAccount -AccountId 'acct_new_selected' -AccessAccountId 'acct_new_selected'))
            $replacementHash = (Read-CockpitAccount -Path $cockpitPath).RawHash

            $result = Update-CockpitAccountFromBridgeAuth `
                -CockpitPath $cockpitPath `
                -OriginalHash $source.RawHash `
                -OriginalDocument $source.Document `
                -BridgeAuthPath $authPath

            $after = Read-CockpitAccount -Path $cockpitPath
            Assert-Equal 'SkippedSourceChanged' $result.Status 'external source replacement must skip token write-back'
            Assert-Equal $replacementHash $after.RawHash 'replacement source bytes must remain exact'
            Assert-Equal 'acct_new_selected' $after.Account.account_id 'replacement account must remain selected'
        }
        finally {
            if ($authPath) { Remove-CockpitBridgeAuthFile -Path $authPath }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }
}

Write-Host "Summary: $($script:Passed) passed, $($script:Failed) failed"
if ($script:Failed -gt 0) { exit 1 }
exit 0
