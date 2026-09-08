$imageModulePath = Join-Path $PSScriptRoot 'CockpitImage.psm1'
Import-Module $imageModulePath -ErrorAction Stop

function Get-CockpitPoolSha256 {
    param([Parameter(Mandatory)][byte[]]$Bytes)

    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace('-', '')
    }
    finally {
        $sha.Dispose()
    }
}

function Get-CockpitPoolAccountKey {
    param([Parameter(Mandatory)][string]$AccountId)

    return Get-CockpitPoolSha256 -Bytes ([Text.Encoding]::UTF8.GetBytes($AccountId))
}

function New-CockpitPoolCounter {
    return [ordered]@{
        FilesScanned = 0
        InvalidFiles = 0
        InvalidEntries = 0
        DuplicateAccounts = 0
    }
}

function Read-CockpitPoolFile {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Nullable[int]]$AccountIndex,
        [switch]$ExactSelection
    )

    try {
        $source = Read-CockpitDocument -Path $Path
    }
    catch {
        if ($ExactSelection) {
            throw 'Selected account file is not valid Cockpit JSON.'
        }
        return [pscustomobject]@{
            InvalidFile = $true
            InvalidEntries = 0
            Candidates = @()
        }
    }

    $document = @($source.Document)
    if ($ExactSelection) {
        $selectedIndex = [int]$AccountIndex
        if ($selectedIndex -lt 1 -or $selectedIndex -gt $document.Count) {
            throw 'Selected AccountIndex is out of range.'
        }
        $indexes = @($selectedIndex - 1)
    }
    else {
        $indexes = @(0..($document.Count - 1))
        if ($document.Count -eq 0) { $indexes = @() }
    }

    $invalidEntries = 0
    $candidates = New-Object System.Collections.Generic.List[object]
    foreach ($index in $indexes) {
        $entry = $document[$index]
        try {
            if ($null -eq $entry -or $entry -isnot [psobject]) {
                throw 'entry is not an object'
            }
            $validated = Assert-CockpitAccount -Account $entry
            $accountKey = Get-CockpitPoolAccountKey -AccountId ([string]$validated.AccessAccountId)
            $fingerprint = Get-CockpitAccountFingerprint -Account $entry
            [void]$candidates.Add([pscustomobject]@{
                Account = $entry
                AccountKey = $accountKey
                SourcePath = $source.Path
                SourceIndex = $index + 1
                OriginalFingerprint = $fingerprint
            })
        }
        catch {
            if ($ExactSelection) {
                throw 'Selected Cockpit account entry is invalid.'
            }
            $invalidEntries++
        }
    }

    return [pscustomobject]@{
        InvalidFile = $false
        InvalidEntries = $invalidEntries
        Candidates = @($candidates | ForEach-Object { $_ })
    }
}

function Get-CockpitPoolSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$AccountDirectory,
        [string]$AccountFile,
        [Nullable[int]]$AccountIndex,
        [string[]]$ExcludedAccountKeys = @()
    )

    $hasIndex = $PSBoundParameters.ContainsKey('AccountIndex') -and $null -ne $AccountIndex
    if ($hasIndex -and [string]::IsNullOrWhiteSpace($AccountFile)) {
        throw 'AccountIndex requires AccountFile.'
    }

    $exactSelection = $hasIndex
    $supportedExtensions = @('.txt', '.json')
    if (-not [string]::IsNullOrWhiteSpace($AccountFile)) {
        if (-not [IO.Path]::IsPathRooted($AccountFile)) {
            throw 'AccountFile must be an absolute TXT or JSON path.'
        }
        if ([IO.Path]::GetExtension($AccountFile) -notin $supportedExtensions) {
            throw 'AccountFile must use the TXT or JSON extension.'
        }
        if (-not [IO.File]::Exists($AccountFile)) {
            throw 'Selected account file was not found.'
        }
        $files = @([IO.FileInfo]([IO.Path]::GetFullPath($AccountFile)))
    }
    else {
        if (-not [IO.Path]::IsPathRooted($AccountDirectory)) {
            throw 'AccountDirectory must be absolute.'
        }
        if (-not [IO.Directory]::Exists($AccountDirectory)) {
            throw 'Cockpit account directory was not found.'
        }
        $files = @(
            Get-ChildItem -LiteralPath $AccountDirectory -File |
                Where-Object { $_.Extension -in $supportedExtensions } |
                Sort-Object -Property FullName
        )
    }

    $counters = New-CockpitPoolCounter
    $seen = @{}
    $excluded = @{}
    foreach ($key in @($ExcludedAccountKeys)) {
        if (-not [string]::IsNullOrWhiteSpace($key)) { $excluded[$key.ToUpperInvariant()] = $true }
    }
    $candidates = New-Object System.Collections.Generic.List[object]

    foreach ($file in $files) {
        $counters.FilesScanned++
        $readParameters = @{
            Path = $file.FullName
        }
        if ($exactSelection) {
            $readParameters.AccountIndex = $AccountIndex
            $readParameters.ExactSelection = $true
        }
        $result = Read-CockpitPoolFile @readParameters
        if ($result.InvalidFile) {
            $counters.InvalidFiles++
            continue
        }
        $counters.InvalidEntries += $result.InvalidEntries

        foreach ($candidate in @($result.Candidates)) {
            $key = $candidate.AccountKey.ToUpperInvariant()
            if ($seen.ContainsKey($key)) {
                $counters.DuplicateAccounts++
                continue
            }
            $seen[$key] = $true
            if (-not $excluded.ContainsKey($key)) {
                [void]$candidates.Add($candidate)
            }
        }
    }

    if ($candidates.Count -eq 0 -and $excluded.Count -eq 0) {
        if (-not [string]::IsNullOrWhiteSpace($AccountFile)) {
            throw 'Selected account source contains no valid accounts.'
        }
        throw 'No valid Cockpit accounts were found.'
    }

    return [pscustomobject]@{
        FilesScanned = $counters.FilesScanned
        ValidAccounts = $candidates.Count
        InvalidFiles = $counters.InvalidFiles
        InvalidEntries = $counters.InvalidEntries
        DuplicateAccounts = $counters.DuplicateAccounts
        Candidates = @($candidates | ForEach-Object { $_ })
    }
}

function Get-CockpitPoolAccountMutexName {
    param([Parameter(Mandatory)][ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$AccountKey)

    return "Local\gpttoimage-account-$($AccountKey.ToUpperInvariant())"
}

function Get-CockpitPoolSnapshotParameters {
    param(
        [Parameter(Mandatory)][string]$AccountDirectory,
        [string]$AccountFile,
        [Nullable[int]]$AccountIndex,
        [string[]]$ExcludedAccountKeys
    )

    $parameters = @{
        AccountDirectory = $AccountDirectory
        ExcludedAccountKeys = @($ExcludedAccountKeys)
    }
    if (-not [string]::IsNullOrWhiteSpace($AccountFile)) {
        $parameters.AccountFile = $AccountFile
    }
    if ($null -ne $AccountIndex) {
        $parameters.AccountIndex = [int]$AccountIndex
    }
    return $parameters
}

function Enter-CockpitPoolCandidate {
    param(
        [Parameter(Mandatory)][string]$AccountDirectory,
        [string]$AccountFile,
        [Nullable[int]]$AccountIndex,
        [string]$RequiredAccountKey,
        [string[]]$ExcludedAccountKeys = @(),
        [Parameter(Mandatory)][DateTimeOffset]$Deadline
    )

    $exactSelection = $null -ne $AccountIndex
    while ($true) {
        if ([DateTimeOffset]::UtcNow -ge $Deadline) {
            throw 'Cockpit account pool is busy; the queue timeout expired.'
        }
        $snapshot = $null
        try {
            $snapshotParameters = Get-CockpitPoolSnapshotParameters `
                -AccountDirectory $AccountDirectory `
                -AccountFile $AccountFile `
                -AccountIndex $AccountIndex `
                -ExcludedAccountKeys $ExcludedAccountKeys
            $snapshot = Get-CockpitPoolSnapshot @snapshotParameters
        }
        catch {
            if ($exactSelection -and -not [string]::IsNullOrWhiteSpace($RequiredAccountKey)) {
                throw 'Selected Cockpit account changed while waiting.'
            }
            if ($exactSelection -or -not [string]::IsNullOrWhiteSpace($AccountFile)) {
                throw
            }
        }

        if ($null -ne $snapshot) {
            if ($exactSelection -and
                -not [string]::IsNullOrWhiteSpace($RequiredAccountKey) -and
                ($snapshot.Candidates.Count -ne 1 -or $snapshot.Candidates[0].AccountKey -cne $RequiredAccountKey)) {
                throw 'Selected Cockpit account changed while waiting.'
            }
            $orderedCandidates = @($snapshot.Candidates | Sort-Object { Get-Random })
            foreach ($candidate in $orderedCandidates) {
                $mutex = New-Object Threading.Mutex($false, (Get-CockpitPoolAccountMutexName -AccountKey $candidate.AccountKey))
                $lockTaken = $false
                $leaseTransferred = $false
                try {
                    try {
                        $lockTaken = $mutex.WaitOne(0)
                    }
                    catch [Threading.AbandonedMutexException] {
                        $lockTaken = $true
                    }
                    if (-not $lockTaken) {
                        continue
                    }

                    $freshParameters = Get-CockpitPoolSnapshotParameters `
                        -AccountDirectory $AccountDirectory `
                        -AccountFile $AccountFile `
                        -AccountIndex $AccountIndex `
                        -ExcludedAccountKeys $ExcludedAccountKeys
                    $fresh = Get-CockpitPoolSnapshot @freshParameters
                    if ($exactSelection -and
                        -not [string]::IsNullOrWhiteSpace($RequiredAccountKey) -and
                        ($fresh.Candidates.Count -ne 1 -or $fresh.Candidates[0].AccountKey -cne $RequiredAccountKey)) {
                        throw 'Selected Cockpit account changed while waiting.'
                    }
                    $freshCandidate = @($fresh.Candidates | Where-Object { $_.AccountKey -ceq $candidate.AccountKey }) | Select-Object -First 1
                    if ($null -eq $freshCandidate) {
                        continue
                    }

                    $leaseTransferred = $true
                    return [pscustomobject]@{
                        Candidate = $freshCandidate
                        Mutex = $mutex
                        Snapshot = $fresh
                    }
                }
                finally {
                    if (-not $leaseTransferred) {
                        if ($lockTaken) {
                            $mutex.ReleaseMutex()
                        }
                        $mutex.Dispose()
                    }
                }
            }
        }

        if ([DateTimeOffset]::UtcNow -ge $Deadline) {
            throw 'Cockpit account pool is busy; the queue timeout expired.'
        }
        Start-Sleep -Milliseconds 250
    }
}

function Exit-CockpitPoolCandidate {
    param($Lease)

    if ($null -eq $Lease -or $null -eq $Lease.Mutex) { return }
    try {
        $Lease.Mutex.ReleaseMutex()
    }
    finally {
        $Lease.Mutex.Dispose()
    }
}

function New-CockpitPoolFailureMessage {
    param([string[]]$Errors)

    $parts = New-Object System.Collections.Generic.List[string]
    $number = 0
    foreach ($errorText in @($Errors)) {
        $number++
        $safe = [string]$errorText
        if ($safe.Length -gt 500) { $safe = $safe.Substring(0, 500) }
        [void]$parts.Add("attempt ${number}: $safe")
    }
    return "Cockpit image generation failed after $number attempt(s): $($parts -join ' | ')"
}

function Invoke-CockpitPoolImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [Parameter(Mandatory)][string]$Out,
        [string]$Size = '1024x1024',
        [string]$Quality = 'high',
        [Alias('References')][string[]]$Reference = @(),
        [switch]$DryRun,
        [Parameter(Mandatory)][string]$AccountDirectory,
        [string]$AccountFile,
        [Nullable[int]]$AccountIndex,
        [ValidateRange(1, 86400)][int]$QueueTimeoutSeconds = 600,
        [Parameter(Mandatory)][string]$RuntimeRoot,
        [Parameter(Mandatory)][string]$NodePath,
        [Parameter(Mandatory)][string]$BridgeCliPath
    )

    Assert-CockpitImageArguments -Prompt $Prompt -Out $Out -Size $Size -Quality $Quality -Reference $Reference
    if (-not [IO.Path]::IsPathRooted($RuntimeRoot)) {
        throw 'RuntimeRoot must be absolute.'
    }
    $snapshotParameters = Get-CockpitPoolSnapshotParameters `
        -AccountDirectory $AccountDirectory `
        -AccountFile $AccountFile `
        -AccountIndex $AccountIndex `
        -ExcludedAccountKeys @()
    $initialSnapshot = Get-CockpitPoolSnapshot @snapshotParameters

    if ($DryRun) {
        return [pscustomobject]@{
            ok = $true
            dry_run = $true
            files_scanned = $initialSnapshot.FilesScanned
            valid_accounts = $initialSnapshot.ValidAccounts
            invalid_files = $initialSnapshot.InvalidFiles
            invalid_entries = $initialSnapshot.InvalidEntries
            duplicate_accounts = $initialSnapshot.DuplicateAccounts
        }
    }
    if (-not [IO.File]::Exists($NodePath)) {
        throw 'NodePath was not found.'
    }
    if (-not [IO.File]::Exists($BridgeCliPath)) {
        throw 'BridgeCliPath was not found.'
    }

    $deadline = [DateTimeOffset]::UtcNow.AddSeconds($QueueTimeoutSeconds)
    $exactSelection = $null -ne $AccountIndex
    $requiredAccountKey = if ($exactSelection) { [string]$initialSnapshot.Candidates[0].AccountKey } else { '' }
    $maximumAttempts = if ($exactSelection) { 1 } else { [Math]::Min(2, $initialSnapshot.ValidAccounts) }
    $attemptedKeys = New-Object System.Collections.Generic.List[string]
    $errors = New-Object System.Collections.Generic.List[string]

    for ($attempt = 1; $attempt -le $maximumAttempts; $attempt++) {
        $lease = $null
        try {
            try {
                $lease = Enter-CockpitPoolCandidate `
                    -AccountDirectory $AccountDirectory `
                    -AccountFile $AccountFile `
                    -AccountIndex $AccountIndex `
                    -RequiredAccountKey $requiredAccountKey `
                    -ExcludedAccountKeys @($attemptedKeys | ForEach-Object { $_ }) `
                    -Deadline $deadline
            }
            catch {
                if ($errors.Count -eq 0) { throw }
                [void]$errors.Add($_.Exception.Message)
                throw (New-CockpitPoolFailureMessage -Errors @($errors | ForEach-Object { $_ }))
            }

            [void]$attemptedKeys.Add([string]$lease.Candidate.AccountKey)
            try {
                $result = Invoke-CockpitSelectedAccountImage `
                    -Prompt $Prompt `
                    -Out $Out `
                    -Size $Size `
                    -Quality $Quality `
                    -Reference $Reference `
                    -Candidate $lease.Candidate `
                    -RuntimeRoot $RuntimeRoot `
                    -NodePath $NodePath `
                    -BridgeCliPath $BridgeCliPath
                $result | Add-Member -NotePropertyName attempts -NotePropertyValue $attempt -Force
                $result | Add-Member -NotePropertyName retry_used -NotePropertyValue ($attempt -gt 1) -Force
                $result | Add-Member -NotePropertyName pool_valid_accounts -NotePropertyValue $initialSnapshot.ValidAccounts -Force
                return $result
            }
            catch {
                [void]$errors.Add($_.Exception.Message)
                if ([IO.File]::Exists([IO.Path]::GetFullPath($Out)) -or $attempt -ge $maximumAttempts) {
                    throw (New-CockpitPoolFailureMessage -Errors @($errors | ForEach-Object { $_ }))
                }
            }
        }
        finally {
            if ($null -ne $lease) {
                Exit-CockpitPoolCandidate -Lease $lease
            }
        }
    }

    throw (New-CockpitPoolFailureMessage -Errors @($errors | ForEach-Object { $_ }))
}

function New-CockpitPoolChatFailureMessage {
    param([string[]]$Errors)

    $parts = New-Object System.Collections.Generic.List[string]
    $number = 0
    foreach ($errorText in @($Errors)) {
        $number++
        $safe = [string]$errorText
        if ($safe.Length -gt 500) { $safe = $safe.Substring(0, 500) }
        [void]$parts.Add("attempt ${number}: $safe")
    }
    return "Cockpit chat failed after $number attempt(s): $($parts -join ' | ')"
}

function Invoke-CockpitPoolChat {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [string]$System,
        [string]$Model,
        [switch]$DryRun,
        [Parameter(Mandatory)][string]$AccountDirectory,
        [string]$AccountFile,
        [Nullable[int]]$AccountIndex,
        [ValidateRange(1, 86400)][int]$QueueTimeoutSeconds = 600,
        [Parameter(Mandatory)][string]$RuntimeRoot,
        [Parameter(Mandatory)][string]$NodePath,
        [Parameter(Mandatory)][string]$BridgeCliPath
    )

    if ([string]::IsNullOrWhiteSpace($Prompt)) { throw 'Chat prompt must not be empty.' }
    if (-not [IO.Path]::IsPathRooted($RuntimeRoot)) { throw 'RuntimeRoot must be absolute.' }
    $snapshotParameters = Get-CockpitPoolSnapshotParameters `
        -AccountDirectory $AccountDirectory `
        -AccountFile $AccountFile `
        -AccountIndex $AccountIndex `
        -ExcludedAccountKeys @()
    $initialSnapshot = Get-CockpitPoolSnapshot @snapshotParameters

    if ($DryRun) {
        return [pscustomobject]@{
            ok = $true
            dry_run = $true
            files_scanned = $initialSnapshot.FilesScanned
            valid_accounts = $initialSnapshot.ValidAccounts
            invalid_files = $initialSnapshot.InvalidFiles
            invalid_entries = $initialSnapshot.InvalidEntries
            duplicate_accounts = $initialSnapshot.DuplicateAccounts
        }
    }
    if (-not [IO.File]::Exists($NodePath)) { throw 'NodePath was not found.' }
    if (-not [IO.File]::Exists($BridgeCliPath)) { throw 'BridgeCliPath was not found.' }

    $deadline = [DateTimeOffset]::UtcNow.AddSeconds($QueueTimeoutSeconds)
    $exactSelection = $null -ne $AccountIndex
    $requiredAccountKey = if ($exactSelection) { [string]$initialSnapshot.Candidates[0].AccountKey } else { '' }
    $maximumAttempts = if ($exactSelection) { 1 } else { [Math]::Min(2, $initialSnapshot.ValidAccounts) }
    $attemptedKeys = New-Object System.Collections.Generic.List[string]
    $errors = New-Object System.Collections.Generic.List[string]

    for ($attempt = 1; $attempt -le $maximumAttempts; $attempt++) {
        $lease = $null
        try {
            try {
                $lease = Enter-CockpitPoolCandidate `
                    -AccountDirectory $AccountDirectory `
                    -AccountFile $AccountFile `
                    -AccountIndex $AccountIndex `
                    -RequiredAccountKey $requiredAccountKey `
                    -ExcludedAccountKeys @($attemptedKeys | ForEach-Object { $_ }) `
                    -Deadline $deadline
            }
            catch {
                if ($errors.Count -eq 0) { throw }
                [void]$errors.Add($_.Exception.Message)
                throw (New-CockpitPoolChatFailureMessage -Errors @($errors | ForEach-Object { $_ }))
            }

            [void]$attemptedKeys.Add([string]$lease.Candidate.AccountKey)
            try {
                $result = Invoke-CockpitSelectedAccountChat `
                    -Prompt $Prompt `
                    -System $System `
                    -Model $Model `
                    -Candidate $lease.Candidate `
                    -RuntimeRoot $RuntimeRoot `
                    -NodePath $NodePath `
                    -BridgeCliPath $BridgeCliPath
                $result | Add-Member -NotePropertyName attempts -NotePropertyValue $attempt -Force
                $result | Add-Member -NotePropertyName retry_used -NotePropertyValue ($attempt -gt 1) -Force
                $result | Add-Member -NotePropertyName pool_valid_accounts -NotePropertyValue $initialSnapshot.ValidAccounts -Force
                return $result
            }
            catch {
                [void]$errors.Add($_.Exception.Message)
                if ($attempt -ge $maximumAttempts) {
                    throw (New-CockpitPoolChatFailureMessage -Errors @($errors | ForEach-Object { $_ }))
                }
            }
        }
        finally {
            if ($null -ne $lease) { Exit-CockpitPoolCandidate -Lease $lease }
        }
    }

    throw (New-CockpitPoolChatFailureMessage -Errors @($errors | ForEach-Object { $_ }))
}

Export-ModuleMember -Function @('Invoke-CockpitPoolImage', 'Invoke-CockpitPoolChat')
