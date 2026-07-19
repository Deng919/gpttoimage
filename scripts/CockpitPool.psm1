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
    if (-not [string]::IsNullOrWhiteSpace($AccountFile)) {
        if (-not [IO.Path]::IsPathRooted($AccountFile)) {
            throw 'AccountFile must be an absolute TXT path.'
        }
        if ([IO.Path]::GetExtension($AccountFile) -ine '.txt') {
            throw 'AccountFile must use the TXT extension.'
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
            Get-ChildItem -LiteralPath $AccountDirectory -Filter '*.txt' -File |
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

Export-ModuleMember -Function @()
