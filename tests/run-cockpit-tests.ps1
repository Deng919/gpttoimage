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
        if ($_.ScriptStackTrace) { Write-Host "  $($_.ScriptStackTrace)" }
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
$poolModulePath = Join-Path $repoRoot 'scripts\CockpitPool.psm1'

Invoke-Test 'Cockpit module imports' {
    Import-Module $modulePath -Force -ErrorAction Stop
}

function Set-TestBridgeRotation {
    param(
        [string]$AuthPath,
        [string]$AccountId,
        [string]$RefreshToken
    )

    $now = [DateTimeOffset]::UtcNow
    $rotated = [ordered]@{
        auth_mode = 'chatgpt'
        tokens = [ordered]@{
            id_token = New-FakeJwt -Claims @{ exp = $now.AddHours(2).ToUnixTimeSeconds() }
            access_token = New-FakeJwt -Claims @{
                exp = $now.AddHours(2).ToUnixTimeSeconds()
                'https://api.openai.com/auth' = @{ chatgpt_account_id = $AccountId }
            }
            refresh_token = $RefreshToken
            account_id = $AccountId
        }
        last_refresh = $now.AddMinutes(1).ToString('o')
    }
    Write-TestJson -Path $AuthPath -Value $rotated
    return $rotated
}

Invoke-Test 'Cockpit pool module imports' {
    Import-Module $poolModulePath -Force -ErrorAction Stop
}

if (Get-Module -Name CockpitPool) {
    Invoke-Test 'Pool discovery scans top-level TXT and JSON files and keeps valid unique accounts' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-pool-discovery-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            [void][IO.Directory]::CreateDirectory((Join-Path $root 'nested'))
            $invalidEntry = New-FakeCockpitAccount -AccountId 'acct_invalid_entry' -AccessAccountId 'acct_invalid_entry'
            $invalidEntry.Remove('refresh_token')

            Write-TestJson -Path (Join-Path $root 'first.txt') -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_pool_one' -AccessAccountId 'acct_pool_one'),
                $invalidEntry,
                (New-FakeCockpitAccount -AccountId 'acct_pool_duplicate' -AccessAccountId 'acct_pool_duplicate')
            )
            Write-TestJson -Path (Join-Path $root 'second.json') -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_pool_two' -AccessAccountId 'acct_pool_two'),
                (New-FakeCockpitAccount -AccountId 'acct_pool_duplicate' -AccessAccountId 'acct_pool_duplicate')
            )
            [IO.File]::WriteAllText((Join-Path $root 'malformed.txt'), '[{"x":1}', (New-Object Text.UTF8Encoding($false)))
            [IO.File]::WriteAllText((Join-Path $root 'object.txt'), '{"x":1}', (New-Object Text.UTF8Encoding($false)))
            Write-TestJson -Path (Join-Path $root 'nested\hidden.json') -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_pool_hidden' -AccessAccountId 'acct_pool_hidden')
            )
            [IO.File]::WriteAllText((Join-Path $root 'ignored.yaml'), 'not relevant', (New-Object Text.UTF8Encoding($false)))

            $poolModule = Get-Module CockpitPool
            $snapshot = & $poolModule { param($Directory) Get-CockpitPoolSnapshot -AccountDirectory $Directory } $root

            Assert-Equal 4 $snapshot.FilesScanned 'only top-level TXT and JSON files must be scanned'
            Assert-Equal 3 $snapshot.ValidAccounts 'three valid unique accounts must remain'
            Assert-Equal 2 $snapshot.InvalidFiles 'malformed and non-array files must be counted'
            Assert-Equal 1 $snapshot.InvalidEntries 'one invalid array entry must be counted'
            Assert-Equal 1 $snapshot.DuplicateAccounts 'one duplicate account must be counted'
            Assert-Equal 3 @($snapshot.Candidates).Count 'candidate list must contain unique accounts only'
            Assert-True (-not (@($snapshot.Candidates.Account.account_id) -contains 'acct_pool_hidden')) 'nested TXT and JSON files must be ignored'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Pool duplicate source selection is deterministic and selector modes are exact' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-pool-select-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $aPath = Join-Path $root 'a.txt'
            $zPath = Join-Path $root 'z.json'
            Write-TestJson -Path $zPath -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_pool_same' -AccessAccountId 'acct_pool_same')
            )
            Write-TestJson -Path $aPath -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_pool_same' -AccessAccountId 'acct_pool_same'),
                (New-FakeCockpitAccount -AccountId 'acct_pool_selected' -AccessAccountId 'acct_pool_selected')
            )

            $poolModule = Get-Module CockpitPool
            $all = & $poolModule { param($Directory) Get-CockpitPoolSnapshot -AccountDirectory $Directory } $root
            $duplicateCandidate = @($all.Candidates | Where-Object { $_.Account.account_id -eq 'acct_pool_same' })[0]
            Assert-Equal ([IO.Path]::GetFullPath($aPath)) $duplicateCandidate.SourcePath 'canonical duplicate source must use sorted path order'

            $fileOnly = & $poolModule { param($Directory, $File) Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File } $root $aPath
            Assert-Equal 2 $fileOnly.ValidAccounts 'AccountFile must restrict discovery to one file'

            $exact = & $poolModule { param($Directory, $File) Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File -AccountIndex 2 } $root $aPath
            Assert-Equal 1 $exact.ValidAccounts 'AccountIndex must select one entry'
            Assert-Equal 'acct_pool_selected' $exact.Candidates[0].Account.account_id 'one-based AccountIndex must select the requested entry'

            $jsonExact = & $poolModule { param($Directory, $File) Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File -AccountIndex 1 } $root $zPath
            Assert-Equal 1 $jsonExact.ValidAccounts 'explicit JSON AccountFile selection must be supported'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Pool explicit selection errors fail without credential or identity text' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-pool-errors-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $validPath = Join-Path $root 'valid.txt'
            $invalidPath = Join-Path $root 'invalid.txt'
            $unsupportedPath = Join-Path $root 'account.yaml'
            Write-TestJson -Path $validPath -Value @((New-FakeCockpitAccount -AccountId 'acct_pool_secret_id' -AccessAccountId 'acct_pool_secret_id'))
            [IO.File]::WriteAllText($invalidPath, '[{"email":"private@example.invalid","access_token":"secret-pool-token"}]', (New-Object Text.UTF8Encoding($false)))
            [IO.File]::WriteAllText($unsupportedPath, '[]', (New-Object Text.UTF8Encoding($false)))
            $poolModule = Get-Module CockpitPool

            Assert-ThrowsLike { & $poolModule { param($Directory) Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountIndex 1 } $root } '*requires AccountFile*' 'AccountIndex alone must fail'
            Assert-ThrowsLike { & $poolModule { param($Directory, $File) Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File } $root (Join-Path $root 'missing.txt') } '*not found*' 'missing AccountFile must fail'
            Assert-ThrowsLike { & $poolModule { param($Directory, $File) Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File } $root $unsupportedPath } '*TXT or JSON*' 'unsupported AccountFile extension must fail'
            Assert-ThrowsLike { & $poolModule { param($Directory, $File) Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File -AccountIndex 2 } $root $validPath } '*out of range*' 'out-of-range index must fail'

            try {
                & $poolModule { param($Directory, $File) Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File -AccountIndex 1 } $root $invalidPath
                throw 'invalid exact entry must fail'
            }
            catch {
                $message = $_.Exception.Message
                Assert-True (-not $message.Contains('private@example.invalid')) 'error must not contain email'
                Assert-True (-not $message.Contains('secret-pool-token')) 'error must not contain token'
                Assert-True (-not $message.Contains('acct_pool_secret_id')) 'error must not contain account identity'
            }
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Pool runs different accounts concurrently across processes' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-pool-parallel-' + [guid]::NewGuid())
        $jobs = @()
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $accounts = Join-Path $root 'accounts'
            [void][IO.Directory]::CreateDirectory($accounts)
            Write-TestJson -Path (Join-Path $accounts 'pool.txt') -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_parallel_one' -AccessAccountId 'acct_parallel_one'),
                (New-FakeCockpitAccount -AccountId 'acct_parallel_two' -AccessAccountId 'acct_parallel_two')
            )
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $captureDir = Join-Path $root 'captures'
            $jobScript = {
                param($PoolModule, $Accounts, $Runtime, $Node, $Bridge, $Out, $CaptureDir)
                $env:FAKE_BRIDGE_MODE = 'success'
                $env:FAKE_BRIDGE_DELAY_MS = '900'
                $env:FAKE_BRIDGE_CAPTURE_DIR = $CaptureDir
                Import-Module $PoolModule -Force -ErrorAction Stop
                Invoke-CockpitPoolImage -Prompt 'parallel pool' -Out $Out -Quality low -AccountDirectory $Accounts -QueueTimeoutSeconds 5 -RuntimeRoot $Runtime -NodePath $Node -BridgeCliPath $Bridge
            }
            $jobs += Start-Job -ScriptBlock $jobScript -ArgumentList $poolModulePath,$accounts,(Join-Path $root 'runtime'),$node,$bridge,(Join-Path $root 'one.png'),$captureDir
            $jobs += Start-Job -ScriptBlock $jobScript -ArgumentList $poolModulePath,$accounts,(Join-Path $root 'runtime'),$node,$bridge,(Join-Path $root 'two.png'),$captureDir

            $completed = Wait-Job -Job $jobs -Timeout 30
            Assert-Equal 2 @($completed).Count 'both pool calls must finish'
            foreach ($job in $jobs) {
                [void](Receive-Job -Job $job -ErrorAction Stop)
                Assert-Equal 'Completed' $job.State 'parallel pool job must complete successfully'
            }
            $captures = @(Get-ChildItem -LiteralPath $captureDir -Filter '*.json' -File | ForEach-Object { [IO.File]::ReadAllText($_.FullName) | ConvertFrom-Json })
            Assert-Equal 2 $captures.Count 'two Bridge attempts must be captured'
            Assert-Equal 2 @($captures.test_account_id | Select-Object -Unique).Count 'parallel calls must use different accounts'
            $overlap = ([long]$captures[0].started -lt [long]$captures[1].ended) -and ([long]$captures[1].started -lt [long]$captures[0].ended)
            Assert-True $overlap 'different account Bridge windows must overlap'
        }
        finally {
            foreach ($job in $jobs) {
                if ($job.State -eq 'Running') { Stop-Job -Job $job -ErrorAction SilentlyContinue }
                Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
            }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Pool serializes one duplicated account across source files' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-pool-duplicate-lock-' + [guid]::NewGuid())
        $jobs = @()
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $accounts = Join-Path $root 'accounts'
            [void][IO.Directory]::CreateDirectory($accounts)
            Write-TestJson -Path (Join-Path $accounts 'a.txt') -Value @((New-FakeCockpitAccount -AccountId 'acct_duplicate_lock' -AccessAccountId 'acct_duplicate_lock'))
            Write-TestJson -Path (Join-Path $accounts 'b.txt') -Value @((New-FakeCockpitAccount -AccountId 'acct_duplicate_lock' -AccessAccountId 'acct_duplicate_lock'))
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $captureDir = Join-Path $root 'captures'
            $jobScript = {
                param($PoolModule, $Accounts, $Runtime, $Node, $Bridge, $Out, $CaptureDir)
                $env:FAKE_BRIDGE_MODE = 'success'
                $env:FAKE_BRIDGE_DELAY_MS = '700'
                $env:FAKE_BRIDGE_CAPTURE_DIR = $CaptureDir
                Import-Module $PoolModule -Force -ErrorAction Stop
                Invoke-CockpitPoolImage -Prompt 'duplicate lock' -Out $Out -Quality low -AccountDirectory $Accounts -QueueTimeoutSeconds 5 -RuntimeRoot $Runtime -NodePath $Node -BridgeCliPath $Bridge
            }
            $jobs += Start-Job -ScriptBlock $jobScript -ArgumentList $poolModulePath,$accounts,(Join-Path $root 'runtime'),$node,$bridge,(Join-Path $root 'one.png'),$captureDir
            $jobs += Start-Job -ScriptBlock $jobScript -ArgumentList $poolModulePath,$accounts,(Join-Path $root 'runtime'),$node,$bridge,(Join-Path $root 'two.png'),$captureDir
            $completed = Wait-Job -Job $jobs -Timeout 30
            Assert-Equal 2 @($completed).Count 'both duplicate-account calls must finish'
            foreach ($job in $jobs) { [void](Receive-Job -Job $job -ErrorAction Stop) }
            $captures = @(Get-ChildItem -LiteralPath $captureDir -Filter '*.json' -File | ForEach-Object { [IO.File]::ReadAllText($_.FullName) | ConvertFrom-Json })
            Assert-Equal 2 $captures.Count 'two serialized attempts must be captured'
            $nonOverlapping = ([long]$captures[0].ended -le [long]$captures[1].started) -or ([long]$captures[1].ended -le [long]$captures[0].started)
            Assert-True $nonOverlapping 'duplicate account Bridge windows must not overlap'
        }
        finally {
            foreach ($job in $jobs) {
                if ($job.State -eq 'Running') { Stop-Job -Job $job -ErrorAction SilentlyContinue }
                Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
            }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Pool waiting request rescans and uses a newly added account' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-pool-rescan-' + [guid]::NewGuid())
        $job = $null
        $heldMutex = $null
        $lockTaken = $false
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $accounts = Join-Path $root 'accounts'
            [void][IO.Directory]::CreateDirectory($accounts)
            Write-TestJson -Path (Join-Path $accounts 'first.txt') -Value @((New-FakeCockpitAccount -AccountId 'acct_rescan_busy' -AccessAccountId 'acct_rescan_busy'))
            $poolModule = Get-Module CockpitPool
            $snapshot = & $poolModule { param($Directory) Get-CockpitPoolSnapshot -AccountDirectory $Directory } $accounts
            $mutexName = & $poolModule { param($Key) Get-CockpitPoolAccountMutexName -AccountKey $Key } $snapshot.Candidates[0].AccountKey
            $heldMutex = New-Object Threading.Mutex($false, $mutexName)
            $lockTaken = $heldMutex.WaitOne(0)
            Assert-True $lockTaken 'test must hold the first account lock'
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $captureDir = Join-Path $root 'captures'
            $jobScript = {
                param($PoolModule, $Accounts, $Runtime, $Node, $Bridge, $Out, $CaptureDir)
                $env:FAKE_BRIDGE_MODE = 'success'
                $env:FAKE_BRIDGE_CAPTURE_DIR = $CaptureDir
                Import-Module $PoolModule -Force -ErrorAction Stop
                Invoke-CockpitPoolImage -Prompt 'rescan' -Out $Out -Quality low -AccountDirectory $Accounts -QueueTimeoutSeconds 5 -RuntimeRoot $Runtime -NodePath $Node -BridgeCliPath $Bridge
            }
            $job = Start-Job -ScriptBlock $jobScript -ArgumentList $poolModulePath,$accounts,(Join-Path $root 'runtime'),$node,$bridge,(Join-Path $root 'rescan.png'),$captureDir
            Start-Sleep -Milliseconds 600
            Write-TestJson -Path (Join-Path $accounts 'new.txt') -Value @((New-FakeCockpitAccount -AccountId 'acct_rescan_new' -AccessAccountId 'acct_rescan_new'))
            $completed = Wait-Job -Job $job -Timeout 15
            Assert-True ($null -ne $completed) 'waiting request must finish after new account appears'
            [void](Receive-Job -Job $job -ErrorAction Stop)
            $capture = Get-ChildItem -LiteralPath $captureDir -Filter '*.json' -File | Select-Object -First 1 | ForEach-Object { [IO.File]::ReadAllText($_.FullName) | ConvertFrom-Json }
            Assert-Equal 'acct_rescan_new' $capture.test_account_id 'waiting request must use the newly discovered free account'
        }
        finally {
            if ($job) {
                if ($job.State -eq 'Running') { Stop-Job -Job $job -ErrorAction SilentlyContinue }
                Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
            }
            if ($lockTaken) { $heldMutex.ReleaseMutex() }
            if ($heldMutex) { $heldMutex.Dispose() }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Exact queued selection fails safely if the selected account changes' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-pool-exact-change-' + [guid]::NewGuid())
        $holderJob = $null
        $requestJob = $null
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $accounts = Join-Path $root 'accounts'
            [void][IO.Directory]::CreateDirectory($accounts)
            $accountFile = Join-Path $accounts 'selected.txt'
            Write-TestJson -Path $accountFile -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_exact_original' -AccessAccountId 'acct_exact_original'),
                (New-FakeCockpitAccount -AccountId 'acct_exact_other' -AccessAccountId 'acct_exact_other')
            )

            $poolModule = Get-Module CockpitPool
            $snapshot = & $poolModule { param($Directory, $File) Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File -AccountIndex 1 } $accounts $accountFile
            $originalKey = $snapshot.Candidates[0].AccountKey
            $mutexName = & $poolModule { param($Key) Get-CockpitPoolAccountMutexName -AccountKey $Key } $originalKey
            $holderReady = Join-Path $root 'holder-ready.txt'
            $holderJob = Start-Job -ScriptBlock {
                param($Name, $ReadyPath)
                $mutex = New-Object Threading.Mutex($false, $Name)
                $taken = $false
                try {
                    $taken = $mutex.WaitOne(0)
                    if (-not $taken) { throw 'holder could not acquire test mutex' }
                    [IO.File]::WriteAllText($ReadyPath, 'ready')
                    Start-Sleep -Seconds 10
                }
                finally {
                    if ($taken) { $mutex.ReleaseMutex() }
                    $mutex.Dispose()
                }
            } -ArgumentList $mutexName,$holderReady

            $wait = [Diagnostics.Stopwatch]::StartNew()
            while (-not (Test-Path -LiteralPath $holderReady) -and $wait.Elapsed.TotalSeconds -lt 5) {
                Start-Sleep -Milliseconds 50
            }
            Assert-True (Test-Path -LiteralPath $holderReady -PathType Leaf) 'separate process must hold the selected account mutex'

            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $captureDir = Join-Path $root 'captures'
            $requestReady = Join-Path $root 'request-ready.txt'
            $out = Join-Path $root 'exact-change.png'
            $requestJob = Start-Job -ScriptBlock {
                param($PoolModule, $Accounts, $AccountFile, $Runtime, $Node, $Bridge, $Out, $CaptureDir, $ReadyPath)
                $env:FAKE_BRIDGE_MODE = 'success'
                $env:FAKE_BRIDGE_CAPTURE_DIR = $CaptureDir
                Import-Module $PoolModule -Force -ErrorAction Stop
                [IO.File]::WriteAllText($ReadyPath, 'ready')
                try {
                    $result = Invoke-CockpitPoolImage -Prompt 'exact change' -Out $Out -Quality low -AccountDirectory $Accounts -AccountFile $AccountFile -AccountIndex 1 -QueueTimeoutSeconds 5 -RuntimeRoot $Runtime -NodePath $Node -BridgeCliPath $Bridge
                    return [pscustomobject]@{ ok = $true; message = ''; attempts = $result.attempts }
                }
                catch {
                    return [pscustomobject]@{ ok = $false; message = $_.Exception.Message; attempts = 0 }
                }
            } -ArgumentList $poolModulePath,$accounts,$accountFile,(Join-Path $root 'runtime'),$node,$bridge,$out,$captureDir,$requestReady

            $wait.Restart()
            while (-not (Test-Path -LiteralPath $requestReady) -and $wait.Elapsed.TotalSeconds -lt 5) {
                Start-Sleep -Milliseconds 50
            }
            Assert-True (Test-Path -LiteralPath $requestReady -PathType Leaf) 'request process must reach the exact invocation'
            Start-Sleep -Milliseconds 750

            Write-TestJson -Path $accountFile -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_exact_replacement' -AccessAccountId 'acct_exact_replacement'),
                (New-FakeCockpitAccount -AccountId 'acct_exact_other' -AccessAccountId 'acct_exact_other')
            )

            $completed = Wait-Job -Job $requestJob -Timeout 15
            Assert-True ($null -ne $completed) 'exact queued request must finish after selection changes'
            $response = Receive-Job -Job $requestJob -ErrorAction Stop
            Assert-True (-not [bool]$response.ok) 'exact queued selection must not drift to the replacement account'
            Assert-True ($response.message -like '*selected Cockpit account changed while waiting*') 'selection change must report a generic safety error'
            Assert-True (-not $response.message.Contains('acct_exact_original')) 'selection change error must not contain the original account identity'
            Assert-True (-not $response.message.Contains('acct_exact_replacement')) 'selection change error must not contain the replacement account identity'
            Assert-True (-not $response.message.Contains($accountFile)) 'selection change error must not contain the source path'
            Assert-True (-not $response.message.Contains($originalKey)) 'selection change error must not contain the account key'
            Assert-True (-not (Test-Path -LiteralPath $out)) 'selection change must not create an image output'
            Assert-Equal 0 @(Get-ChildItem -LiteralPath $captureDir -Filter '*.json' -File -ErrorAction SilentlyContinue).Count 'selection change must not invoke Bridge'
        }
        finally {
            foreach ($job in @($requestJob, $holderJob)) {
                if ($job) {
                    if ($job.State -eq 'Running') { Stop-Job -Job $job -ErrorAction SilentlyContinue }
                    Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
                }
            }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Pool queue timeout is bounded and identity-free' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-pool-timeout-' + [guid]::NewGuid())
        $holderJob = $null
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $accounts = Join-Path $root 'accounts'
            [void][IO.Directory]::CreateDirectory($accounts)
            Write-TestJson -Path (Join-Path $accounts 'busy.txt') -Value @((New-FakeCockpitAccount -AccountId 'acct_timeout_private' -AccessAccountId 'acct_timeout_private'))
            $poolModule = Get-Module CockpitPool
            $snapshot = & $poolModule { param($Directory) Get-CockpitPoolSnapshot -AccountDirectory $Directory } $accounts
            $mutexName = & $poolModule { param($Key) Get-CockpitPoolAccountMutexName -AccountKey $Key } $snapshot.Candidates[0].AccountKey
            $readyPath = Join-Path $root 'holder-ready.txt'
            $holderJob = Start-Job -ScriptBlock {
                param($Name, $ReadyPath)
                $mutex = New-Object Threading.Mutex($false, $Name)
                $taken = $false
                try {
                    $taken = $mutex.WaitOne(0)
                    if (-not $taken) { throw 'holder could not acquire test mutex' }
                    [IO.File]::WriteAllText($ReadyPath, 'ready')
                    Start-Sleep -Seconds 5
                }
                finally {
                    if ($taken) { $mutex.ReleaseMutex() }
                    $mutex.Dispose()
                }
            } -ArgumentList $mutexName,$readyPath
            $wait = [Diagnostics.Stopwatch]::StartNew()
            while (-not (Test-Path -LiteralPath $readyPath) -and $wait.Elapsed.TotalSeconds -lt 5) {
                Start-Sleep -Milliseconds 50
            }
            Assert-True (Test-Path -LiteralPath $readyPath -PathType Leaf) 'separate process must hold the account mutex'
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $started = [Diagnostics.Stopwatch]::StartNew()
            $message = $null
            try {
                Invoke-CockpitPoolImage -Prompt 'timeout' -Out (Join-Path $root 'timeout.png') -Quality low -AccountDirectory $accounts -QueueTimeoutSeconds 1 -RuntimeRoot (Join-Path $root 'runtime') -NodePath $node -BridgeCliPath $bridge
            }
            catch { $message = $_.Exception.Message }
            $started.Stop()
            Assert-True ($message -like '*account pool is busy*') 'timeout must report a generic pool-busy error'
            Assert-True (-not $message.Contains('acct_timeout_private')) 'timeout must not contain account identity'
            Assert-True ($started.Elapsed.TotalSeconds -lt 3) 'one-second queue timeout must remain bounded'
        }
        finally {
            if ($holderJob) {
                if ($holderJob.State -eq 'Running') { Stop-Job -Job $holderJob -ErrorAction SilentlyContinue }
                Remove-Job -Job $holderJob -Force -ErrorAction SilentlyContinue
            }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Pool never leases an account after the shared queue deadline' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-pool-expired-deadline-' + [guid]::NewGuid())
        $lease = $null
        try {
            [void][IO.Directory]::CreateDirectory($root)
            Write-TestJson -Path (Join-Path $root 'available.txt') -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_expired_deadline' -AccessAccountId 'acct_expired_deadline')
            )
            $poolModule = Get-Module CockpitPool
            $message = $null
            try {
                $lease = & $poolModule {
                    param($Directory, $Deadline)
                    Enter-CockpitPoolCandidate -AccountDirectory $Directory -Deadline $Deadline
                } $root ([DateTimeOffset]::UtcNow.AddSeconds(-1))
            }
            catch {
                $message = $_.Exception.Message
            }

            Assert-True ($message -like '*account pool is busy*') 'an expired shared deadline must fail before leasing an available account'
            Assert-True (-not $message.Contains('acct_expired_deadline')) 'expired deadline error must not contain account identity'
        }
        finally {
            if ($lease) {
                $poolModule = Get-Module CockpitPool
                & $poolModule { param($HeldLease) Exit-CockpitPoolCandidate -Lease $HeldLease } $lease
            }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Pool retries one different account after an eligible first failure' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-pool-retry-' + [guid]::NewGuid())
        $previousMode = $env:FAKE_BRIDGE_MODE
        $previousMarker = $env:FAKE_BRIDGE_FAIL_ONCE_MARKER
        $previousCaptureDir = $env:FAKE_BRIDGE_CAPTURE_DIR
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $accounts = Join-Path $root 'accounts'
            [void][IO.Directory]::CreateDirectory($accounts)
            Write-TestJson -Path (Join-Path $accounts 'pool.txt') -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_retry_one' -AccessAccountId 'acct_retry_one'),
                (New-FakeCockpitAccount -AccountId 'acct_retry_two' -AccessAccountId 'acct_retry_two')
            )
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $captureDir = Join-Path $root 'captures'
            $env:FAKE_BRIDGE_MODE = 'fail-once'
            $env:FAKE_BRIDGE_FAIL_ONCE_MARKER = Join-Path $root 'failed-once.marker'
            $env:FAKE_BRIDGE_CAPTURE_DIR = $captureDir

            $result = Invoke-CockpitPoolImage -Prompt 'retry' -Out (Join-Path $root 'retry.png') -Quality low -AccountDirectory $accounts -QueueTimeoutSeconds 5 -RuntimeRoot (Join-Path $root 'runtime') -NodePath $node -BridgeCliPath $bridge
            $captures = @(Get-ChildItem -LiteralPath $captureDir -Filter '*.json' -File | ForEach-Object { [IO.File]::ReadAllText($_.FullName) | ConvertFrom-Json })
            Assert-Equal 2 $result.attempts 'eligible failure must use two attempts'
            Assert-True ([bool]$result.retry_used) 'eligible failure must report retry use'
            Assert-Equal 2 $captures.Count 'retry must invoke Bridge twice'
            Assert-Equal 2 @($captures.test_account_id | Select-Object -Unique).Count 'retry must use a different account'
        }
        finally {
            $env:FAKE_BRIDGE_MODE = $previousMode
            $env:FAKE_BRIDGE_FAIL_ONCE_MARKER = $previousMarker
            $env:FAKE_BRIDGE_CAPTURE_DIR = $previousCaptureDir
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Pool stops after two failed Bridge attempts with safe summaries' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-pool-two-failures-' + [guid]::NewGuid())
        $previousMode = $env:FAKE_BRIDGE_MODE
        $previousCaptureDir = $env:FAKE_BRIDGE_CAPTURE_DIR
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $accounts = Join-Path $root 'accounts'
            [void][IO.Directory]::CreateDirectory($accounts)
            Write-TestJson -Path (Join-Path $accounts 'pool.txt') -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_failure_one' -AccessAccountId 'acct_failure_one'),
                (New-FakeCockpitAccount -AccountId 'acct_failure_two' -AccessAccountId 'acct_failure_two')
            )
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $captureDir = Join-Path $root 'captures'
            $env:FAKE_BRIDGE_MODE = 'fail'
            $env:FAKE_BRIDGE_CAPTURE_DIR = $captureDir

            $message = $null
            try {
                Invoke-CockpitPoolImage -Prompt 'two failures' -Out (Join-Path $root 'failure.png') -Quality low -AccountDirectory $accounts -QueueTimeoutSeconds 5 -RuntimeRoot (Join-Path $root 'runtime') -NodePath $node -BridgeCliPath $bridge
            }
            catch {
                $message = $_.Exception.Message
            }

            $captures = @(Get-ChildItem -LiteralPath $captureDir -Filter '*.json' -File | ForEach-Object { [IO.File]::ReadAllText($_.FullName) | ConvertFrom-Json })
            Assert-True ($message -like '*after 2 attempt(s)*') 'two Bridge failures must report exactly two attempts'
            Assert-True ($message -like '*attempt 1*attempt 2*') 'two Bridge failures must retain ordered safe summaries'
            Assert-True (-not $message.Contains('acct_failure_one')) 'two-failure error must not contain the first account identity'
            Assert-True (-not $message.Contains('acct_failure_two')) 'two-failure error must not contain the second account identity'
            Assert-True (-not $message.Contains($accounts)) 'two-failure error must not contain account source paths'
            Assert-Equal 2 $captures.Count 'two Bridge failures must invoke Bridge exactly twice'
            Assert-Equal 2 @($captures.test_account_id | Select-Object -Unique).Count 'two failed attempts must use different accounts'
        }
        finally {
            $env:FAKE_BRIDGE_MODE = $previousMode
            $env:FAKE_BRIDGE_CAPTURE_DIR = $previousCaptureDir
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Pool stops after one failed attempt when only one account is valid' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-pool-one-failure-' + [guid]::NewGuid())
        $previousMode = $env:FAKE_BRIDGE_MODE
        $previousCaptureDir = $env:FAKE_BRIDGE_CAPTURE_DIR
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $accounts = Join-Path $root 'accounts'
            [void][IO.Directory]::CreateDirectory($accounts)
            Write-TestJson -Path (Join-Path $accounts 'pool.txt') -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_single_failure' -AccessAccountId 'acct_single_failure')
            )
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $captureDir = Join-Path $root 'captures'
            $env:FAKE_BRIDGE_MODE = 'fail'
            $env:FAKE_BRIDGE_CAPTURE_DIR = $captureDir

            $watch = [Diagnostics.Stopwatch]::StartNew()
            $message = $null
            try {
                Invoke-CockpitPoolImage -Prompt 'one failure' -Out (Join-Path $root 'failure.png') -Quality low -AccountDirectory $accounts -QueueTimeoutSeconds 3 -RuntimeRoot (Join-Path $root 'runtime') -NodePath $node -BridgeCliPath $bridge
            }
            catch {
                $message = $_.Exception.Message
            }
            $watch.Stop()

            Assert-True ($message -like '*after 1 attempt(s)*') 'one valid account must produce exactly one failed attempt'
            Assert-Equal 1 @(Get-ChildItem -LiteralPath $captureDir -Filter '*.json' -File).Count 'one valid account must invoke Bridge exactly once'
            Assert-True ($watch.Elapsed.TotalSeconds -lt 2) 'one-account failure must not wait for the queue timeout'
        }
        finally {
            $env:FAKE_BRIDGE_MODE = $previousMode
            $env:FAKE_BRIDGE_CAPTURE_DIR = $previousCaptureDir
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Pool does not retry after output creation or exact account selection' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-pool-no-retry-' + [guid]::NewGuid())
        $previousMode = $env:FAKE_BRIDGE_MODE
        $previousCaptureDir = $env:FAKE_BRIDGE_CAPTURE_DIR
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $accounts = Join-Path $root 'accounts'
            [void][IO.Directory]::CreateDirectory($accounts)
            $accountFile = Join-Path $accounts 'pool.txt'
            Write-TestJson -Path $accountFile -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_no_retry_one' -AccessAccountId 'acct_no_retry_one'),
                (New-FakeCockpitAccount -AccountId 'acct_no_retry_two' -AccessAccountId 'acct_no_retry_two')
            )
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $captureDir = Join-Path $root 'captures-output'
            $env:FAKE_BRIDGE_MODE = 'fail-with-output'
            $env:FAKE_BRIDGE_CAPTURE_DIR = $captureDir
            $out = Join-Path $root 'partial.png'
            Assert-ThrowsLike { Invoke-CockpitPoolImage -Prompt 'partial' -Out $out -Quality low -AccountDirectory $accounts -QueueTimeoutSeconds 5 -RuntimeRoot (Join-Path $root 'runtime') -NodePath $node -BridgeCliPath $bridge } '*attempt 1*' 'output-producing failure must stop after one attempt'
            Assert-True (Test-Path -LiteralPath $out -PathType Leaf) 'partial output must be preserved'
            Assert-Equal 1 @(Get-ChildItem -LiteralPath $captureDir -Filter '*.json' -File).Count 'output-producing failure must not retry'

            $exactCapture = Join-Path $root 'captures-exact'
            $env:FAKE_BRIDGE_MODE = 'fail'
            $env:FAKE_BRIDGE_CAPTURE_DIR = $exactCapture
            Assert-ThrowsLike { Invoke-CockpitPoolImage -Prompt 'exact' -Out (Join-Path $root 'exact.png') -Quality low -AccountDirectory $accounts -AccountFile $accountFile -AccountIndex 1 -QueueTimeoutSeconds 5 -RuntimeRoot (Join-Path $root 'runtime') -NodePath $node -BridgeCliPath $bridge } '*attempt 1*' 'exact selection failure must stop after one attempt'
            Assert-Equal 1 @(Get-ChildItem -LiteralPath $exactCapture -Filter '*.json' -File).Count 'exact selection must not switch accounts'
        }
        finally {
            $env:FAKE_BRIDGE_MODE = $previousMode
            $env:FAKE_BRIDGE_CAPTURE_DIR = $previousCaptureDir
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }
}

if (Get-Module -Name CockpitImage) {
    Invoke-Test 'Cockpit document reader preserves empty and multi-account arrays' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-document-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $path = Join-Path $root 'accounts.txt'
            $imageModule = Get-Module CockpitImage

            Write-TestJson -Path $path -Value @()
            $empty = & $imageModule { param($DocumentPath) Read-CockpitDocument -Path $DocumentPath } $path
            Assert-Equal 0 @($empty.Document).Count 'document reader must preserve an empty array'

            Write-TestJson -Path $path -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_document_one' -AccessAccountId 'acct_document_one'),
                (New-FakeCockpitAccount -AccountId 'acct_document_two' -AccessAccountId 'acct_document_two')
            )
            $multiple = & $imageModule { param($DocumentPath) Read-CockpitDocument -Path $DocumentPath } $path
            Assert-Equal 2 @($multiple.Document).Count 'document reader must preserve multiple entries'
            Assert-True ($multiple.RawBytes.Length -gt 0) 'document reader must retain raw bytes'
            Assert-True ($multiple.RawHash -match '^[0-9A-F]{64}$') 'document reader must return a stable uppercase hash'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Cockpit document reader rejects malformed non-array and invalid UTF-8 inputs safely' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-document-invalid-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $path = Join-Path $root 'accounts.txt'
            $imageModule = Get-Module CockpitImage

            [IO.File]::WriteAllText($path, '{"value":1}', (New-Object Text.UTF8Encoding($false)))
            Assert-ThrowsLike { & $imageModule { param($DocumentPath) Read-CockpitDocument -Path $DocumentPath } $path } '*top-level array*' 'non-array input must fail safely'

            [IO.File]::WriteAllText($path, '[{"value":1}', (New-Object Text.UTF8Encoding($false)))
            Assert-ThrowsLike { & $imageModule { param($DocumentPath) Read-CockpitDocument -Path $DocumentPath } $path } '*valid JSON*' 'malformed input must fail safely'

            [IO.File]::WriteAllBytes($path, [byte[]](0x5B, 0xFF, 0x5D))
            Assert-ThrowsLike { & $imageModule { param($DocumentPath) Read-CockpitDocument -Path $DocumentPath } $path } '*valid UTF-8*' 'invalid UTF-8 must fail safely'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Cockpit authentication fingerprint is deterministic and covers all refresh fields' {
        $imageModule = Get-Module CockpitImage
        $account = (ConvertTo-Json -InputObject (New-FakeCockpitAccount) -Depth 10) | ConvertFrom-Json
        $first = & $imageModule { param($Value) Get-CockpitAccountFingerprint -Account $Value } $account
        $second = & $imageModule { param($Value) Get-CockpitAccountFingerprint -Account $Value } $account

        Assert-Equal $first $second 'same authentication fields must have the same fingerprint'
        Assert-True ($first -match '^[0-9A-F]{64}$') 'fingerprint must be uppercase SHA-256'

        foreach ($field in @('id_token', 'access_token', 'refresh_token', 'account_id', 'last_refresh')) {
            $changed = (ConvertTo-Json -InputObject $account -Depth 10) | ConvertFrom-Json
            $changed.$field = ([string]$changed.$field) + '-changed'
            $changedFingerprint = & $imageModule { param($Value) Get-CockpitAccountFingerprint -Account $Value } $changed
            Assert-True ($changedFingerprint -cne $first) "fingerprint must cover $field"
        }
    }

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
            $acl = (Get-Item -LiteralPath $authPath -ErrorAction Stop).GetAccessControl()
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

    Invoke-Test 'Selected entry refresh follows account identity after array reordering' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-entry-reorder-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $cockpitPath = Join-Path $root 'accounts.txt'
            $first = New-FakeCockpitAccount -AccountId 'acct_merge_first' -AccessAccountId 'acct_merge_first'
            $second = New-FakeCockpitAccount -AccountId 'acct_merge_second' -AccessAccountId 'acct_merge_second'
            Write-TestJson -Path $cockpitPath -Value @($first, $second)

            $poolModule = Get-Module CockpitPool
            $candidate = (& $poolModule { param($Directory, $File) Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File -AccountIndex 2 } $root $cockpitPath).Candidates[0]
            $authPath = New-CockpitBridgeAuthFile -Account $candidate.Account -RuntimeDirectory (Join-Path $root 'runtime')
            [void](Set-TestBridgeRotation -AuthPath $authPath -AccountId 'acct_merge_second' -RefreshToken 'fake-merge-second-rotated')

            Write-TestJson -Path $cockpitPath -Value @($second, $first)
            $imageModule = Get-Module CockpitImage
            $result = & $imageModule {
                param($SourcePath, $AccountKey, $Fingerprint, $BridgeAuthPath)
                Update-CockpitAccountEntryFromBridgeAuth -SourcePath $SourcePath -AccountKey $AccountKey -OriginalFingerprint $Fingerprint -BridgeAuthPath $BridgeAuthPath
            } $cockpitPath $candidate.AccountKey $candidate.OriginalFingerprint $authPath

            $document = Read-CockpitDocument -Path $cockpitPath
            $updatedSecond = @($document.Document | Where-Object { $_.account_id -eq 'acct_merge_second' })[0]
            $unchangedFirst = @($document.Document | Where-Object { $_.account_id -eq 'acct_merge_first' })[0]
            $bytes = [IO.File]::ReadAllBytes($cockpitPath)

            Assert-Equal 'Updated' $result.Status 'reordered target must still be updated'
            Assert-Equal 'fake-merge-second-rotated' $updatedSecond.refresh_token 'target refresh token must be merged'
            Assert-Equal 'fake-refresh-token' $unchangedFirst.refresh_token 'other account authentication must remain unchanged'
            Assert-Equal 'keep-this' $updatedSecond.preserved_metadata 'target metadata must be preserved'
            Assert-Equal 2 @($document.Document).Count 'multi-account array shape must be preserved'
            Assert-True (-not ($bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191)) 'merged source must be UTF-8 without BOM'
            Assert-Equal 0 @(Get-ChildItem -LiteralPath $root -Filter '*.cockpit-write-*.tmp' -File).Count 'merge temp file must not remain'
        }
        finally {
            if ($authPath) { Remove-CockpitBridgeAuthFile -Path $authPath }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Two account refreshes merge into one source without lost updates' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-entry-two-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $cockpitPath = Join-Path $root 'accounts.txt'
            Write-TestJson -Path $cockpitPath -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_merge_a' -AccessAccountId 'acct_merge_a'),
                (New-FakeCockpitAccount -AccountId 'acct_merge_b' -AccessAccountId 'acct_merge_b')
            )
            $poolModule = Get-Module CockpitPool
            $snapshot = & $poolModule { param($Directory, $File) Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File } $root $cockpitPath
            $candidateA = @($snapshot.Candidates | Where-Object { $_.Account.account_id -eq 'acct_merge_a' })[0]
            $candidateB = @($snapshot.Candidates | Where-Object { $_.Account.account_id -eq 'acct_merge_b' })[0]
            $authA = New-CockpitBridgeAuthFile -Account $candidateA.Account -RuntimeDirectory (Join-Path $root 'runtime-a')
            $authB = New-CockpitBridgeAuthFile -Account $candidateB.Account -RuntimeDirectory (Join-Path $root 'runtime-b')
            [void](Set-TestBridgeRotation -AuthPath $authA -AccountId 'acct_merge_a' -RefreshToken 'fake-merge-a-rotated')
            [void](Set-TestBridgeRotation -AuthPath $authB -AccountId 'acct_merge_b' -RefreshToken 'fake-merge-b-rotated')
            $imageModule = Get-Module CockpitImage

            $resultA = & $imageModule { param($P,$K,$F,$A) Update-CockpitAccountEntryFromBridgeAuth -SourcePath $P -AccountKey $K -OriginalFingerprint $F -BridgeAuthPath $A } $cockpitPath $candidateA.AccountKey $candidateA.OriginalFingerprint $authA
            $resultB = & $imageModule { param($P,$K,$F,$A) Update-CockpitAccountEntryFromBridgeAuth -SourcePath $P -AccountKey $K -OriginalFingerprint $F -BridgeAuthPath $A } $cockpitPath $candidateB.AccountKey $candidateB.OriginalFingerprint $authB
            $document = Read-CockpitDocument -Path $cockpitPath
            $updatedA = @($document.Document | Where-Object { $_.account_id -eq 'acct_merge_a' })[0]
            $updatedB = @($document.Document | Where-Object { $_.account_id -eq 'acct_merge_b' })[0]

            Assert-Equal 'Updated' $resultA.Status 'first account refresh must update'
            Assert-Equal 'Updated' $resultB.Status 'second account refresh must update despite first file change'
            Assert-Equal 'fake-merge-a-rotated' $updatedA.refresh_token 'first refresh must remain after second write'
            Assert-Equal 'fake-merge-b-rotated' $updatedB.refresh_token 'second refresh must be merged'
            Assert-Equal 'keep-this' $updatedA.preserved_metadata 'first metadata must remain'
            Assert-Equal 'keep-this' $updatedB.preserved_metadata 'second metadata must remain'
        }
        finally {
            if ($authA) { Remove-CockpitBridgeAuthFile -Path $authA }
            if ($authB) { Remove-CockpitBridgeAuthFile -Path $authB }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Selected entry refresh skips only target changes and tolerates other account changes' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-entry-skip-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $cockpitPath = Join-Path $root 'accounts.txt'
            $first = New-FakeCockpitAccount -AccountId 'acct_skip_target' -AccessAccountId 'acct_skip_target'
            $second = New-FakeCockpitAccount -AccountId 'acct_skip_other' -AccessAccountId 'acct_skip_other'
            Write-TestJson -Path $cockpitPath -Value @($first, $second)
            $poolModule = Get-Module CockpitPool
            $candidate = (& $poolModule { param($Directory, $File) Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File -AccountIndex 1 } $root $cockpitPath).Candidates[0]
            $authPath = New-CockpitBridgeAuthFile -Account $candidate.Account -RuntimeDirectory (Join-Path $root 'runtime')
            [void](Set-TestBridgeRotation -AuthPath $authPath -AccountId 'acct_skip_target' -RefreshToken 'fake-skip-rotated')
            $imageModule = Get-Module CockpitImage

            $second.preserved_metadata = 'changed-other-only'
            Write-TestJson -Path $cockpitPath -Value @($first, $second)
            $otherChanged = & $imageModule { param($P,$K,$F,$A) Update-CockpitAccountEntryFromBridgeAuth -SourcePath $P -AccountKey $K -OriginalFingerprint $F -BridgeAuthPath $A } $cockpitPath $candidate.AccountKey $candidate.OriginalFingerprint $authPath
            Assert-Equal 'Updated' $otherChanged.Status 'other account metadata change must not block target merge'

            Write-TestJson -Path $cockpitPath -Value @($first, $second)
            $changedTarget = (ConvertTo-Json -InputObject $first -Depth 10) | ConvertFrom-Json
            $changedTarget.refresh_token = 'user-replaced-target-refresh'
            Write-TestJson -Path $cockpitPath -Value @($changedTarget, $second)
            $targetChanged = & $imageModule { param($P,$K,$F,$A) Update-CockpitAccountEntryFromBridgeAuth -SourcePath $P -AccountKey $K -OriginalFingerprint $F -BridgeAuthPath $A } $cockpitPath $candidate.AccountKey $candidate.OriginalFingerprint $authPath
            Assert-Equal 'SkippedSourceChanged' $targetChanged.Status 'target authentication change must skip merge'

            Write-TestJson -Path $cockpitPath -Value @($second)
            $targetMissing = & $imageModule { param($P,$K,$F,$A) Update-CockpitAccountEntryFromBridgeAuth -SourcePath $P -AccountKey $K -OriginalFingerprint $F -BridgeAuthPath $A } $cockpitPath $candidate.AccountKey $candidate.OriginalFingerprint $authPath
            Assert-Equal 'SkippedSourceChanged' $targetMissing.Status 'missing target must skip merge'

            Write-TestJson -Path $cockpitPath -Value @($first, $first, $second)
            $targetDuplicated = & $imageModule { param($P,$K,$F,$A) Update-CockpitAccountEntryFromBridgeAuth -SourcePath $P -AccountKey $K -OriginalFingerprint $F -BridgeAuthPath $A } $cockpitPath $candidate.AccountKey $candidate.OriginalFingerprint $authPath
            Assert-Equal 'SkippedSourceChanged' $targetDuplicated.Status 'duplicated target must skip merge'
        }
        finally {
            if ($authPath) { Remove-CockpitBridgeAuthFile -Path $authPath }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Image invocation rejects invalid output, size, quality, and references before starting the bridge' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-args-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $cockpitPath = Join-Path $root 'codexID.txt'
            Write-TestJson -Path $cockpitPath -Value @((New-FakeCockpitAccount))
            $common = @{
                Prompt = 'fake prompt'
                CockpitPath = $cockpitPath
                RuntimeDirectory = (Join-Path $root 'runtime')
                NodePath = 'C:\does-not-run\node.exe'
                BridgeCliPath = 'C:\does-not-run\bridge.js'
                DryRun = $true
            }

            Assert-ThrowsLike { Invoke-CockpitImage @common -Out 'relative.png' } '*absolute*' 'relative output must fail'
            Assert-ThrowsLike { Invoke-CockpitImage @common -Out (Join-Path $root 'x.png') -Size '800x600' } '*Size*' 'unsupported size must fail'
            Assert-ThrowsLike { Invoke-CockpitImage @common -Out (Join-Path $root 'x.png') -Quality 'ultra' } '*Quality*' 'unsupported quality must fail'
            Assert-ThrowsLike { Invoke-CockpitImage @common -Out (Join-Path $root 'x.png') -Reference @(1..9 | ForEach-Object { "https://example.invalid/$_.png" }) } '*eight*' 'more than eight references must fail'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Successful image invocation sends prompt by stdin and cleans runtime auth' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-process-' + [guid]::NewGuid())
        $previousMode = $env:FAKE_BRIDGE_MODE
        $previousCapture = $env:FAKE_BRIDGE_CAPTURE
        $previousAuth = $env:CHATGPT_BRIDGE_AUTH_FILE
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $cockpitPath = Join-Path $root 'codexID.txt'
            $runtime = Join-Path $root 'runtime'
            $out = Join-Path $root 'image.png'
            $capture = Join-Path $root 'capture.json'
            $reference = Join-Path $root 'reference.png'
            [IO.File]::WriteAllBytes($reference, [byte[]](137, 80, 78, 71, 13, 10, 26, 10))
            Write-TestJson -Path $cockpitPath -Value @((New-FakeCockpitAccount))
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $env:FAKE_BRIDGE_MODE = 'success'
            $env:FAKE_BRIDGE_CAPTURE = $capture
            Remove-Item Env:\CHATGPT_BRIDGE_AUTH_FILE -ErrorAction SilentlyContinue

            $result = Invoke-CockpitImage `
                -Prompt 'prompt passed only through stdin' `
                -Out $out `
                -Size '1536x1024' `
                -Quality 'low' `
                -Reference @($reference, 'https://example.invalid/style.png') `
                -CockpitPath $cockpitPath `
                -RuntimeDirectory $runtime `
                -NodePath $node `
                -BridgeCliPath $bridge
            $captured = [IO.File]::ReadAllText($capture, [Text.Encoding]::UTF8) | ConvertFrom-Json

            Assert-True ([bool]$result.ok) 'successful bridge result must be returned'
            Assert-True (Test-Path -LiteralPath $out -PathType Leaf) 'fake bridge must create the image'
            Assert-Equal 'prompt passed only through stdin' $captured.prompt 'prompt must arrive through stdin'
            Assert-Equal '1536x1024' $captured.size 'size must be forwarded'
            Assert-Equal 'low' $captured.quality 'quality must be forwarded'
            Assert-Equal 2 @($captured.references).Count 'references must be forwarded'
            Assert-Equal ([IO.Path]::GetFullPath($root)) $captured.working_directory 'child working directory must allow access to local references'
            Assert-True ([bool]$captured.auth_file_was_present) 'child must receive the runtime auth path'
            Assert-True ($null -eq $env:CHATGPT_BRIDGE_AUTH_FILE) 'parent process auth environment must remain unset'
            Assert-Equal 0 @(Get-ChildItem -LiteralPath $runtime -Filter 'auth-*.json' -File -ErrorAction SilentlyContinue).Count 'runtime auth must be removed after success'
        }
        finally {
            $env:FAKE_BRIDGE_MODE = $previousMode
            $env:FAKE_BRIDGE_CAPTURE = $previousCapture
            $env:CHATGPT_BRIDGE_AUTH_FILE = $previousAuth
            if ($null -eq $previousAuth) { Remove-Item Env:\CHATGPT_BRIDGE_AUTH_FILE -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Selected account invocation isolates runtime cleanup by account key' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-selected-runtime-' + [guid]::NewGuid())
        $previousMode = $env:FAKE_BRIDGE_MODE
        $previousCapture = $env:FAKE_BRIDGE_CAPTURE
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $cockpitPath = Join-Path $root 'accounts.txt'
            $runtimeRoot = Join-Path $root 'runtime-root'
            $out = Join-Path $root 'selected.png'
            $capture = Join-Path $root 'selected.json'
            Write-TestJson -Path $cockpitPath -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_selected_runtime' -AccessAccountId 'acct_selected_runtime')
            )
            $poolModule = Get-Module CockpitPool
            $candidate = (& $poolModule { param($Directory, $File) Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File -AccountIndex 1 } $root $cockpitPath).Candidates[0]
            $otherRuntime = Join-Path $runtimeRoot ('F' * 64)
            [void][IO.Directory]::CreateDirectory($otherRuntime)
            $otherAuth = Join-Path $otherRuntime ('auth-{0}.json' -f ([guid]::NewGuid().ToString('N')))
            [IO.File]::WriteAllText($otherAuth, '{"keep":true}', (New-Object Text.UTF8Encoding($false)))
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $env:FAKE_BRIDGE_MODE = 'success'
            $env:FAKE_BRIDGE_CAPTURE = $capture
            $imageModule = Get-Module CockpitImage

            $result = & $imageModule {
                param($Prompt,$Out,$Candidate,$RuntimeRoot,$Node,$Bridge)
                Invoke-CockpitSelectedAccountImage -Prompt $Prompt -Out $Out -Size 1024x1024 -Quality low -Reference @() -Candidate $Candidate -RuntimeRoot $RuntimeRoot -NodePath $Node -BridgeCliPath $Bridge
            } 'selected account runtime' $out $candidate $runtimeRoot $node $bridge
            $captured = [IO.File]::ReadAllText($capture, [Text.Encoding]::UTF8) | ConvertFrom-Json
            $selectedRuntime = Join-Path $runtimeRoot $candidate.AccountKey

            Assert-True ([bool]$result.ok) 'selected account invocation must return Bridge success'
            Assert-Equal 'Unchanged' $result.auth_update 'selected account invocation must report refresh status'
            Assert-Equal 'acct_selected_runtime' $captured.test_account_id 'selected candidate must supply its own authentication'
            Assert-True (Test-Path -LiteralPath $otherAuth -PathType Leaf) 'cleanup must not remove another account runtime auth'
            Assert-Equal 0 @(Get-ChildItem -LiteralPath $selectedRuntime -Filter 'auth-*.json' -File -ErrorAction SilentlyContinue).Count 'selected account runtime auth must be cleaned'
        }
        finally {
            $env:FAKE_BRIDGE_MODE = $previousMode
            $env:FAKE_BRIDGE_CAPTURE = $previousCapture
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Selected account failure redacts identity source hash and runtime paths' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-selected-redact-' + [guid]::NewGuid())
        $previousMode = $env:FAKE_BRIDGE_MODE
        $previousExtra = $env:FAKE_BRIDGE_EXTRA_SECRET
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $cockpitPath = Join-Path $root 'private-source.txt'
            $runtimeRoot = Join-Path $root 'private-runtime'
            Write-TestJson -Path $cockpitPath -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_selected_private' -AccessAccountId 'acct_selected_private')
            )
            $poolModule = Get-Module CockpitPool
            $candidate = (& $poolModule { param($Directory, $File) Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File -AccountIndex 1 } $root $cockpitPath).Candidates[0]
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $env:FAKE_BRIDGE_MODE = 'identity-fail'
            $env:FAKE_BRIDGE_EXTRA_SECRET = $cockpitPath
            $imageModule = Get-Module CockpitImage
            $message = $null
            try {
                & $imageModule {
                    param($Out,$Candidate,$RuntimeRoot,$Node,$Bridge)
                    Invoke-CockpitSelectedAccountImage -Prompt 'redact' -Out $Out -Size 1024x1024 -Quality low -Reference @() -Candidate $Candidate -RuntimeRoot $RuntimeRoot -NodePath $Node -BridgeCliPath $Bridge
                } (Join-Path $root 'fail.png') $candidate $runtimeRoot $node $bridge
            }
            catch {
                $message = $_.Exception.Message
            }

            Assert-True (-not [string]::IsNullOrWhiteSpace($message)) 'selected account failure must throw'
            Assert-True ($message -like '*Bridge image command failed*') 'selected account failure must come from the Bridge attempt'
            foreach ($secret in @(
                [string]$candidate.Account.id_token,
                [string]$candidate.Account.access_token,
                [string]$candidate.Account.refresh_token,
                [string]$candidate.Account.account_id,
                [string]$candidate.Account.email,
                [string]$candidate.AccountKey,
                [string]$candidate.SourcePath,
                [string](Join-Path $runtimeRoot $candidate.AccountKey)
            )) {
                Assert-True (-not $message.Contains($secret)) 'selected account failure must redact every identity and path value'
            }
        }
        finally {
            $env:FAKE_BRIDGE_MODE = $previousMode
            $env:FAKE_BRIDGE_EXTRA_SECRET = $previousExtra
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Each image invocation re-reads the current Cockpit account file' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-reread-' + [guid]::NewGuid())
        $previousMode = $env:FAKE_BRIDGE_MODE
        $previousCapture = $env:FAKE_BRIDGE_CAPTURE
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $cockpitPath = Join-Path $root 'codexID.txt'
            $runtime = Join-Path $root 'runtime'
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $env:FAKE_BRIDGE_MODE = 'success'

            Write-TestJson -Path $cockpitPath -Value @((New-FakeCockpitAccount -AccountId 'acct_first_test' -AccessAccountId 'acct_first_test'))
            $env:FAKE_BRIDGE_CAPTURE = Join-Path $root 'first.json'
            [void](Invoke-CockpitImage -Prompt 'first' -Out (Join-Path $root 'first.png') -Quality low -CockpitPath $cockpitPath -RuntimeDirectory $runtime -NodePath $node -BridgeCliPath $bridge)

            Write-TestJson -Path $cockpitPath -Value @((New-FakeCockpitAccount -AccountId 'acct_second_test' -AccessAccountId 'acct_second_test'))
            $env:FAKE_BRIDGE_CAPTURE = Join-Path $root 'second.json'
            [void](Invoke-CockpitImage -Prompt 'second' -Out (Join-Path $root 'second.png') -Quality low -CockpitPath $cockpitPath -RuntimeDirectory $runtime -NodePath $node -BridgeCliPath $bridge)

            $first = [IO.File]::ReadAllText((Join-Path $root 'first.json')) | ConvertFrom-Json
            $second = [IO.File]::ReadAllText((Join-Path $root 'second.json')) | ConvertFrom-Json
            Assert-Equal 'acct_first_test' $first.test_account_id 'first invocation must use first selected account'
            Assert-Equal 'acct_second_test' $second.test_account_id 'second invocation must use replacement account'
        }
        finally {
            $env:FAKE_BRIDGE_MODE = $previousMode
            $env:FAKE_BRIDGE_CAPTURE = $previousCapture
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Bridge failure is redacted, persists rotation, and cleans runtime auth' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-failure-' + [guid]::NewGuid())
        $previousMode = $env:FAKE_BRIDGE_MODE
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $cockpitPath = Join-Path $root 'codexID.txt'
            $runtime = Join-Path $root 'runtime'
            Write-TestJson -Path $cockpitPath -Value @((New-FakeCockpitAccount))
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $env:FAKE_BRIDGE_MODE = 'rotate-fail'

            $message = $null
            try {
                [void](Invoke-CockpitImage -Prompt 'failure' -Out (Join-Path $root 'fail.png') -Quality low -CockpitPath $cockpitPath -RuntimeDirectory $runtime -NodePath $node -BridgeCliPath $bridge)
            }
            catch {
                $message = $_.Exception.Message
            }

            $after = Read-CockpitAccount -Path $cockpitPath
            Assert-True (-not [string]::IsNullOrWhiteSpace($message)) 'bridge failure must throw'
            Assert-True (-not $message.Contains('fake-refresh-token')) 'original refresh token must be redacted'
            Assert-True (-not $message.Contains('fake-process-rotated-refresh')) 'rotated refresh token must be redacted'
            Assert-Equal 'fake-process-rotated-refresh' $after.Account.refresh_token 'rotated token must persist despite image failure'
            Assert-Equal 0 @(Get-ChildItem -LiteralPath $runtime -Filter 'auth-*.json' -File -ErrorAction SilentlyContinue).Count 'runtime auth must be removed after failure'
        }
        finally {
            $env:FAKE_BRIDGE_MODE = $previousMode
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Concurrent image calls using one Cockpit file are serialized across processes' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-mutex-' + [guid]::NewGuid())
        $jobs = @()
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $cockpitPath = Join-Path $root 'codexID.txt'
            Write-TestJson -Path $cockpitPath -Value @((New-FakeCockpitAccount))
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $jobScript = {
                param($ModulePath, $Node, $Bridge, $Cockpit, $Runtime, $Out, $Capture)
                $env:FAKE_BRIDGE_MODE = 'success'
                $env:FAKE_BRIDGE_DELAY_MS = '800'
                $env:FAKE_BRIDGE_CAPTURE = $Capture
                Import-Module $ModulePath -Force -ErrorAction Stop
                Invoke-CockpitImage -Prompt 'mutex test' -Out $Out -Quality low -CockpitPath $Cockpit -RuntimeDirectory $Runtime -NodePath $Node -BridgeCliPath $Bridge
            }

            $jobs += Start-Job -ScriptBlock $jobScript -ArgumentList @(
                $modulePath, $node, $bridge, $cockpitPath,
                (Join-Path $root 'runtime-1'), (Join-Path $root 'one.png'), (Join-Path $root 'one.json')
            )
            $jobs += Start-Job -ScriptBlock $jobScript -ArgumentList @(
                $modulePath, $node, $bridge, $cockpitPath,
                (Join-Path $root 'runtime-2'), (Join-Path $root 'two.png'), (Join-Path $root 'two.json')
            )

            $completed = Wait-Job -Job $jobs -Timeout 30
            Assert-Equal 2 @($completed).Count 'both concurrent calls must finish'
            foreach ($job in $jobs) {
                [void](Receive-Job -Job $job -ErrorAction Stop)
                Assert-Equal 'Completed' $job.State 'concurrent job must complete successfully'
            }

            $one = [IO.File]::ReadAllText((Join-Path $root 'one.json')) | ConvertFrom-Json
            $two = [IO.File]::ReadAllText((Join-Path $root 'two.json')) | ConvertFrom-Json
            $nonOverlapping = ([long]$one.ended -le [long]$two.started) -or ([long]$two.ended -le [long]$one.started)
            Assert-True $nonOverlapping 'fake bridge execution windows must not overlap'
        }
        finally {
            foreach ($job in $jobs) {
                if ($job.State -eq 'Running') { Stop-Job -Job $job -ErrorAction SilentlyContinue }
                Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
            }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Legacy and pool entry points share the same per-account lock' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cross-entry-lock-' + [guid]::NewGuid())
        $jobs = @()
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $accounts = Join-Path $root 'accounts'
            [void][IO.Directory]::CreateDirectory($accounts)
            $accountFile = Join-Path $accounts 'shared.txt'
            Write-TestJson -Path $accountFile -Value @((New-FakeCockpitAccount -AccountId 'acct_cross_entry' -AccessAccountId 'acct_cross_entry'))
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $legacyReady = Join-Path $root 'legacy-ready.txt'

            $legacyScript = {
                param($ModulePath, $Node, $Bridge, $Cockpit, $Runtime, $Out, $Capture, $Ready)
                $env:FAKE_BRIDGE_MODE = 'success'
                $env:FAKE_BRIDGE_DELAY_MS = '1600'
                $env:FAKE_BRIDGE_CAPTURE = $Capture
                Import-Module $ModulePath -Force -ErrorAction Stop
                [IO.File]::WriteAllText($Ready, 'ready')
                Invoke-CockpitImage -Prompt 'legacy lock domain' -Out $Out -Quality low -CockpitPath $Cockpit -RuntimeDirectory $Runtime -NodePath $Node -BridgeCliPath $Bridge
            }
            $poolScript = {
                param($PoolModulePath, $Accounts, $AccountFile, $Node, $Bridge, $Runtime, $Out, $Capture)
                $env:FAKE_BRIDGE_MODE = 'success'
                $env:FAKE_BRIDGE_DELAY_MS = '600'
                $env:FAKE_BRIDGE_CAPTURE = $Capture
                Import-Module $PoolModulePath -Force -ErrorAction Stop
                Invoke-CockpitPoolImage -Prompt 'pool lock domain' -Out $Out -Quality low -AccountDirectory $Accounts -AccountFile $AccountFile -AccountIndex 1 -QueueTimeoutSeconds 10 -RuntimeRoot $Runtime -NodePath $Node -BridgeCliPath $Bridge
            }

            $jobs += Start-Job -ScriptBlock $legacyScript -ArgumentList $modulePath,$node,$bridge,$accountFile,(Join-Path $root 'legacy-runtime'),(Join-Path $root 'legacy.png'),(Join-Path $root 'legacy.json'),$legacyReady
            $wait = [Diagnostics.Stopwatch]::StartNew()
            while (-not (Test-Path -LiteralPath $legacyReady) -and $wait.Elapsed.TotalSeconds -lt 5) {
                Start-Sleep -Milliseconds 50
            }
            Assert-True (Test-Path -LiteralPath $legacyReady -PathType Leaf) 'legacy process must reach its invocation'
            Start-Sleep -Milliseconds 800
            $jobs += Start-Job -ScriptBlock $poolScript -ArgumentList $poolModulePath,$accounts,$accountFile,$node,$bridge,(Join-Path $root 'pool-runtime'),(Join-Path $root 'pool.png'),(Join-Path $root 'pool.json')

            $completed = Wait-Job -Job $jobs -Timeout 30
            Assert-Equal 2 @($completed).Count 'legacy and pool calls must both finish'
            foreach ($job in $jobs) {
                [void](Receive-Job -Job $job -ErrorAction Stop)
                Assert-Equal 'Completed' $job.State 'cross-entry job must complete successfully'
            }

            $legacy = [IO.File]::ReadAllText((Join-Path $root 'legacy.json')) | ConvertFrom-Json
            $pool = [IO.File]::ReadAllText((Join-Path $root 'pool.json')) | ConvertFrom-Json
            $nonOverlapping = ([long]$legacy.ended -le [long]$pool.started) -or ([long]$pool.ended -le [long]$legacy.started)
            Assert-True $nonOverlapping 'legacy and pool Bridge windows for one account must not overlap'
        }
        finally {
            foreach ($job in $jobs) {
                if ($job.State -eq 'Running') { Stop-Job -Job $job -ErrorAction SilentlyContinue }
                Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
            }
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Public wrapper forwards parameters and emits one compact JSON result' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-entry-' + [guid]::NewGuid())
        $previousMode = $env:FAKE_BRIDGE_MODE
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $cockpitPath = Join-Path $root 'codexID.txt'
            $out = Join-Path $root 'entry.png'
            Write-TestJson -Path $cockpitPath -Value @((New-FakeCockpitAccount))
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $entry = Join-Path $repoRoot 'scripts\Invoke-CockpitImage.ps1'
            $env:FAKE_BRIDGE_MODE = 'success'

            $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $entry `
                -Prompt 'entry prompt' `
                -Out $out `
                -Size '1024x1536' `
                -Quality 'medium' `
                -CockpitPath $cockpitPath `
                -RuntimeDirectory (Join-Path $root 'runtime') `
                -NodePath $node `
                -BridgeCliPath $bridge
            $exitCode = $LASTEXITCODE
            $lines = @($output)
            $result = ($lines -join "`n") | ConvertFrom-Json

            Assert-Equal 0 $exitCode 'public wrapper must exit zero'
            Assert-Equal 1 $lines.Count 'public wrapper must emit one JSON line'
            Assert-True ([bool]$result.ok) 'public wrapper result must report success'
            Assert-Equal ([IO.Path]::GetFullPath($out)) $result.file 'public wrapper must return the absolute output path'
            Assert-Equal 1 $result.attempts 'legacy CockpitPath alias must route through one pool attempt'
        }
        finally {
            $env:FAKE_BRIDGE_MODE = $previousMode
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Public wrapper exposes aggregate pool dry-run and exact selectors' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-entry-pool-' + [guid]::NewGuid())
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $accountFile = Join-Path $root 'accounts.txt'
            Write-TestJson -Path $accountFile -Value @(
                (New-FakeCockpitAccount -AccountId 'acct_entry_pool_one' -AccessAccountId 'acct_entry_pool_one'),
                (New-FakeCockpitAccount -AccountId 'acct_entry_pool_two' -AccessAccountId 'acct_entry_pool_two')
            )
            $entry = Join-Path $repoRoot 'scripts\Invoke-CockpitImage.ps1'
            $out = Join-Path $root 'dry-run.png'
            $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $entry `
                -Prompt 'dry-run' `
                -Out $out `
                -DryRun `
                -AccountDirectory $root `
                -AccountFile $accountFile `
                -AccountIndex 2 `
                -QueueTimeoutSeconds 7 `
                -RuntimeDirectory (Join-Path $root 'runtime') `
                -NodePath 'C:\does-not-run\node.exe' `
                -BridgeCliPath 'C:\does-not-run\bridge.js'
            $exitCode = $LASTEXITCODE
            $lines = @($output)
            $result = ($lines -join "`n") | ConvertFrom-Json

            Assert-Equal 0 $exitCode 'pool dry-run wrapper must exit zero'
            Assert-Equal 1 $lines.Count 'pool dry-run wrapper must emit one JSON line'
            Assert-True ([bool]$result.dry_run) 'pool dry-run must report dry_run'
            Assert-Equal 1 $result.valid_accounts 'exact selector must validate one account'
            Assert-True (-not (Test-Path -LiteralPath $out)) 'pool dry-run must not create output'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Pool chat forwards prompt system and model through selected account auth' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-pool-chat-' + [guid]::NewGuid())
        $previousMode = $env:FAKE_BRIDGE_MODE
        $previousCapture = $env:FAKE_BRIDGE_CAPTURE
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $accountFile = Join-Path $root 'account.txt'
            $runtimeRoot = Join-Path $root 'runtime'
            $capture = Join-Path $root 'chat-capture.json'
            Write-TestJson -Path $accountFile -Value @((New-FakeCockpitAccount -AccountId 'acct_chat_test' -AccessAccountId 'acct_chat_test'))
            $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
            $bridge = Join-Path $repoRoot 'tests\fixtures\fake-image-bridge.mjs'
            $env:FAKE_BRIDGE_MODE = 'success'
            $env:FAKE_BRIDGE_CAPTURE = $capture

            $chatParameters = @{
                Prompt = 'hello account pool'
                System = 'answer briefly'
                Model = 'gpt-5-chat-test'
                AccountDirectory = $root
                AccountFile = $accountFile
                RuntimeRoot = $runtimeRoot
                NodePath = $node
                BridgeCliPath = $bridge
            }
            $result = Invoke-CockpitPoolChat @chatParameters
            $captured = [IO.File]::ReadAllText($capture, [Text.Encoding]::UTF8) | ConvertFrom-Json

            Assert-True ([bool]$result.ok) 'pool chat must return a successful result'
            Assert-Equal 'fake response: hello account pool' $result.content 'pool chat must return bridge text'
            Assert-Equal 'gpt-5-chat-test' $result.model 'pool chat must report the selected model'
            Assert-Equal 'hello account pool' $captured.request.prompt 'chat prompt must be forwarded through stdin JSON'
            Assert-Equal 'answer briefly' $captured.request.system 'chat system prompt must be forwarded'
            Assert-Equal 'acct_chat_test' $captured.test_account_id 'selected account auth must reach the bridge'
            Assert-Equal 1 $result.attempts 'exact account chat must use one attempt'
            Assert-Equal 0 @(Get-ChildItem -LiteralPath $runtimeRoot -Filter 'auth-*.json' -File -Recurse -ErrorAction SilentlyContinue).Count 'chat runtime auth must be cleaned'
        }
        finally {
            $env:FAKE_BRIDGE_MODE = $previousMode
            $env:FAKE_BRIDGE_CAPTURE = $previousCapture
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Image output lease serializes a path and rejects overwrite after waiting' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-output-lock-' + [guid]::NewGuid())
        $jobs = @()
        try {
            [void][IO.Directory]::CreateDirectory($root)
            $out = Join-Path $root 'same.png'
            $ready = Join-Path $root 'ready.marker'
            $holder = {
                param($Module, $Out, $Ready)
                Import-Module $Module -Force
                $lease = Enter-CockpitImageOutputLease -Out $Out -Deadline ([DateTimeOffset]::UtcNow.AddSeconds(5))
                try {
                    [IO.File]::WriteAllText($Ready, 'ready')
                    Start-Sleep -Milliseconds 700
                    [IO.File]::WriteAllBytes($Out, [byte[]](137, 80, 78, 71, 13, 10, 26, 10))
                }
                finally {
                    Exit-CockpitImageOutputLease -Lease $lease
                }
            }
            $contender = {
                param($Module, $Out)
                Import-Module $Module -Force
                try {
                    $lease = Enter-CockpitImageOutputLease -Out $Out -Deadline ([DateTimeOffset]::UtcNow.AddSeconds(5))
                    try { return 'unexpected-success' } finally { Exit-CockpitImageOutputLease -Lease $lease }
                }
                catch { return $_.Exception.Message }
            }
            $jobs += Start-Job -ScriptBlock $holder -ArgumentList $modulePath,$out,$ready
            $deadline = [DateTimeOffset]::UtcNow.AddSeconds(3)
            while (-not (Test-Path -LiteralPath $ready -PathType Leaf) -and [DateTimeOffset]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 50 }
            Assert-True (Test-Path -LiteralPath $ready -PathType Leaf) 'holder must acquire the output lease'
            $jobs += Start-Job -ScriptBlock $contender -ArgumentList $modulePath,$out
            $null = $jobs | Wait-Job -Timeout 20
            Assert-True (@($jobs | Where-Object { $_.State -ne 'Completed' }).Count -eq 0) 'both output lease jobs must finish'
            $messages = @($jobs | Receive-Job | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            Assert-True (@($messages | Where-Object { $_ -like '*already exists*' }).Count -eq 1) 'contender must reject the output created while it waited'
            Assert-True (-not ($messages -contains 'unexpected-success')) 'contender must never acquire an already-created output path'
        }
        finally {
            $jobs | Stop-Job -ErrorAction SilentlyContinue
            $jobs | Remove-Job -Force -ErrorAction SilentlyContinue
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Public wrapper defaults to the shared LocalAppData Bridge installation' {
        $entry = Join-Path $repoRoot 'scripts\Invoke-CockpitImage.ps1'
        $tokens = $null
        $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($entry, [ref]$tokens, [ref]$parseErrors)
        $parameter = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'BridgeCliPath' }
        $expression = $parameter.DefaultValue.Extent.Text
        $evaluated = & ([scriptblock]::Create($expression))
        $expected = Join-Path $env:LOCALAPPDATA 'gpttoimage\chatgpt-bridge\node_modules\chatgpt-bridge\dist\cli.js'

        Assert-Equal 0 $parseErrors.Count 'entry script must parse without errors'
        Assert-Equal $expected $evaluated 'Bridge default must use the shared LocalAppData installation path'

        $accountDirectoryParameter = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'AccountDirectory' }
        $accountDirectoryExpression = $accountDirectoryParameter.DefaultValue.Extent.Text
        $accountDirectoryDefault = & ([scriptblock]::Create($accountDirectoryExpression))
        Assert-Equal 'D:\CodexTools\codexID' $accountDirectoryDefault 'entry script must default to the account pool directory'

        $timeoutParameter = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'QueueTimeoutSeconds' }
        Assert-Equal '600' $timeoutParameter.DefaultValue.Extent.Text 'entry script must default to a 600-second queue timeout'
    }

    Invoke-Test 'Cockpit wrapper installer WhatIf performs no writes' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-install-whatif-' + [guid]::NewGuid())
        try {
            $installDir = Join-Path $root 'installed'
            $agentsPath = Join-Path $root 'codex\AGENTS.md'
            $installer = Join-Path $repoRoot 'install-cockpit-wrapper.ps1'

            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer `
                -InstallDir $installDir `
                -AgentsPath $agentsPath `
                -WhatIf | Out-Null
            Assert-Equal 0 $LASTEXITCODE 'installer WhatIf must exit zero'
            Assert-True (-not (Test-Path -LiteralPath $root)) 'installer WhatIf must create no directories or files'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }

    Invoke-Test 'Cockpit wrapper installer is idempotent and backs up Agent instructions once' {
        $root = Join-Path ([IO.Path]::GetTempPath()) ('gpttoimage-cockpit-install-' + [guid]::NewGuid())
        try {
            $installDir = Join-Path $root 'installed'
            $agentsPath = Join-Path $root 'codex\AGENTS.md'
            $installer = Join-Path $repoRoot 'install-cockpit-wrapper.ps1'
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $agentsPath))
            $original = "# Existing instructions`n`nKeep this section.`n"
            [IO.File]::WriteAllText($agentsPath, $original, (New-Object Text.UTF8Encoding($false)))

            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer -InstallDir $installDir -AgentsPath $agentsPath | Out-Null
            Assert-Equal 0 $LASTEXITCODE 'first installer run must exit zero'
            $firstContent = [IO.File]::ReadAllText($agentsPath, [Text.Encoding]::UTF8)
            $backups = @(Get-ChildItem -LiteralPath (Split-Path -Parent $agentsPath) -Filter 'AGENTS.md.gpttoimage-*.bak' -File)

            Assert-True (Test-Path -LiteralPath (Join-Path $installDir 'generate-current-account.ps1') -PathType Leaf) 'installed entry script must exist'
            Assert-True (Test-Path -LiteralPath (Join-Path $installDir 'chat-current-account.ps1') -PathType Leaf) 'installed chat entry script must exist'
            Assert-True (Test-Path -LiteralPath (Join-Path $installDir 'invoke-pool-mcp.ps1') -PathType Leaf) 'installed MCP pool runner must exist'
            Assert-True (Test-Path -LiteralPath (Join-Path $installDir 'pool-tool-client.mjs') -PathType Leaf) 'installed MCP pool client must exist'
            Assert-True (Test-Path -LiteralPath (Join-Path $installDir 'CockpitImage.psm1') -PathType Leaf) 'installed module must exist'
            Assert-True (Test-Path -LiteralPath (Join-Path $installDir 'CockpitPool.psm1') -PathType Leaf) 'installed pool module must exist'
            Assert-True $firstContent.Contains($original.TrimEnd()) 'existing Agent instructions must be preserved'
            Assert-Equal 1 ([regex]::Matches($firstContent, [regex]::Escape('<!-- >>> gpttoimage cockpit wrapper >>> -->')).Count) 'one Agent managed block must exist'
            Assert-True $firstContent.Contains((Join-Path $installDir 'generate-current-account.ps1')) 'Agent block must name the installed wrapper'
            Assert-True $firstContent.Contains('same account pool') 'Agent block must explain shared MCP and wrapper account routing'
            Assert-True $firstContent.Contains('An explicit MCP request may use the MCP tool') 'Agent block must preserve explicit MCP routing'
            Assert-True $firstContent.Contains('PowerShell array of up to eight values') 'Agent block must explain multi-reference array syntax'
            Assert-True $firstContent.Contains('same filesystem root') 'Agent block must explain the local-reference root constraint'
            Assert-True $firstContent.Contains('scans top-level `*.txt` and `*.json` files') 'Agent block must explain non-recursive TXT and JSON pool scanning'
            Assert-True $firstContent.Contains('multiple accounts per file') 'Agent block must allow multiple accounts per supported file'
            Assert-True $firstContent.Contains('Different accounts may run concurrently') 'Agent block must explain distinct-account concurrency'
            Assert-True $firstContent.Contains('The same account remains serialized') 'Agent block must explain same-account serialization'
            Assert-True $firstContent.Contains('omit `model`') 'Agent block must allow dynamic chat selection'
            Assert-True $firstContent.Contains('explicitly supplies `model`') 'Agent block must preserve explicit chat models'
            Assert-True $firstContent.Contains('must not add its own model fallback loop') 'Agent block must prevent duplicate retries'
            Assert-Equal 1 $backups.Count 'first changed install must create one Agent backup'
            Assert-Equal $original ([IO.File]::ReadAllText($backups[0].FullName, [Text.Encoding]::UTF8)) 'Agent backup bytes must preserve original text'

            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer -InstallDir $installDir -AgentsPath $agentsPath | Out-Null
            Assert-Equal 0 $LASTEXITCODE 'second installer run must exit zero'
            $secondContent = [IO.File]::ReadAllText($agentsPath, [Text.Encoding]::UTF8)
            $backupsAfter = @(Get-ChildItem -LiteralPath (Split-Path -Parent $agentsPath) -Filter 'AGENTS.md.gpttoimage-*.bak' -File)
            Assert-Equal $firstContent $secondContent 'repeated install must leave Agent text unchanged'
            Assert-Equal 1 $backupsAfter.Count 'idempotent install must not create another Agent backup'
        }
        finally {
            if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
        }
    }
}

Write-Host "Summary: $($script:Passed) passed, $($script:Failed) failed"
if ($script:Failed -gt 0) { exit 1 }
exit 0
