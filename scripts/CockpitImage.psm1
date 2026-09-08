function Get-CockpitSha256 {
    param([Parameter(Mandatory)][byte[]]$Bytes)

    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace('-', '')
    }
    finally {
        $sha.Dispose()
    }
}

function ConvertFrom-CockpitJwt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string]$FieldName
    )

    $parts = $Token.Split('.')
    if ($parts.Count -ne 3 -or [string]::IsNullOrWhiteSpace($parts[1])) {
        throw "$FieldName is not a valid JWT."
    }

    $encoded = $parts[1].Replace('-', '+').Replace('_', '/')
    switch ($encoded.Length % 4) {
        0 { }
        2 { $encoded += '==' }
        3 { $encoded += '=' }
        default { throw "$FieldName is not a valid JWT." }
    }

    try {
        $bytes = [Convert]::FromBase64String($encoded)
        $json = (New-Object Text.UTF8Encoding($false, $true)).GetString($bytes)
        $payload = $json | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "$FieldName is not a valid JWT."
    }

    if ($null -eq $payload -or $payload -isnot [psobject]) {
        throw "$FieldName is not a valid JWT."
    }
    return $payload
}

function Get-CockpitJwtAccountId {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Payload)

    $namespaceName = 'https://api.openai.com/auth'
    if ($Payload.PSObject.Properties.Name -contains $namespaceName) {
        $namespace = $Payload.$namespaceName
        if ($null -ne $namespace -and
            $namespace.PSObject.Properties.Name -contains 'chatgpt_account_id' -and
            $namespace.chatgpt_account_id -is [string] -and
            -not [string]::IsNullOrWhiteSpace($namespace.chatgpt_account_id)) {
            return [string]$namespace.chatgpt_account_id
        }
    }

    if ($Payload.PSObject.Properties.Name -contains 'chatgpt_account_id' -and
        $Payload.chatgpt_account_id -is [string] -and
        -not [string]::IsNullOrWhiteSpace($Payload.chatgpt_account_id)) {
        return [string]$Payload.chatgpt_account_id
    }

    return $null
}

function Assert-CockpitAccount {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Account)

    foreach ($field in @('id_token', 'access_token', 'refresh_token', 'account_id', 'last_refresh')) {
        if ($Account.PSObject.Properties.Name -notcontains $field -or
            $Account.$field -isnot [string] -or
            [string]::IsNullOrWhiteSpace([string]$Account.$field)) {
            throw "Cockpit field '$field' must be a non-empty string."
        }
    }

    $idPayload = ConvertFrom-CockpitJwt -Token ([string]$Account.id_token) -FieldName 'id_token'
    $accessPayload = ConvertFrom-CockpitJwt -Token ([string]$Account.access_token) -FieldName 'access_token'

    if ($accessPayload.PSObject.Properties.Name -notcontains 'exp' -or
        $accessPayload.exp -is [string] -or
        $null -eq $accessPayload.exp) {
        throw "access_token JWT exp claim must be numeric."
    }

    $expirySeconds = 0L
    if (-not [long]::TryParse(
        [string]$accessPayload.exp,
        [Globalization.NumberStyles]::Integer,
        [Globalization.CultureInfo]::InvariantCulture,
        [ref]$expirySeconds
    )) {
        throw "access_token JWT exp claim must be numeric."
    }

    $accessAccountId = Get-CockpitJwtAccountId -Payload $accessPayload
    if ([string]::IsNullOrWhiteSpace($accessAccountId)) {
        throw 'access_token JWT does not contain a ChatGPT account claim.'
    }
    if ($accessAccountId -cne [string]$Account.account_id) {
        throw 'access_token account claim does not match Cockpit account_id.'
    }

    $lastRefresh = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParse(
        [string]$Account.last_refresh,
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::RoundtripKind,
        [ref]$lastRefresh
    )) {
        throw "Cockpit field 'last_refresh' must be an ISO-8601 timestamp."
    }

    return [pscustomobject]@{
        IdPayload = $idPayload
        AccessPayload = $accessPayload
        AccessAccountId = $accessAccountId
        AccessExpiryUtc = [DateTimeOffset]::FromUnixTimeSeconds($expirySeconds)
        LastRefreshUtc = $lastRefresh
    }
}

function ConvertFrom-CockpitJson {
    param([Parameter(Mandatory)][string]$Text)

    # PowerShell 7.5 otherwise converts ISO strings to DateTime, unlike Windows PowerShell.
    if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) {
        return ConvertFrom-Json -InputObject $Text -DateKind String -ErrorAction Stop
    }
    return ConvertFrom-Json -InputObject $Text -ErrorAction Stop
}

function Read-CockpitDocument {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not [IO.Path]::IsPathRooted($Path)) {
        throw 'Cockpit account path must be absolute.'
    }
    if (-not [IO.File]::Exists($Path)) {
        throw 'Cockpit account file was not found.'
    }

    $rawBytes = [IO.File]::ReadAllBytes($Path)
    try {
        $rawText = (New-Object Text.UTF8Encoding($false, $true)).GetString($rawBytes)
    }
    catch {
        throw 'Cockpit account file must be valid UTF-8.'
    }

    $trimmed = $rawText.Trim()
    if (-not $trimmed.StartsWith('[') -or -not $trimmed.EndsWith(']')) {
        throw 'Cockpit account file must be valid JSON with a top-level array.'
    }

    try {
        $parsed = ConvertFrom-CockpitJson -Text $rawText
    }
    catch {
        throw 'Cockpit account file must contain valid JSON.'
    }

    $document = @($parsed)
    return [pscustomobject]@{
        Path = [IO.Path]::GetFullPath($Path)
        RawBytes = $rawBytes
        RawHash = Get-CockpitSha256 -Bytes $rawBytes
        Document = $document
    }
}

function Get-CockpitAccountFingerprint {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Account)

    $builder = New-Object Text.StringBuilder
    foreach ($field in @('id_token', 'access_token', 'refresh_token', 'account_id', 'last_refresh')) {
        $value = [string]$Account.$field
        [void]$builder.Append($field.Length.ToString([Globalization.CultureInfo]::InvariantCulture))
        [void]$builder.Append(':')
        [void]$builder.Append($field)
        [void]$builder.Append('=')
        [void]$builder.Append($value.Length.ToString([Globalization.CultureInfo]::InvariantCulture))
        [void]$builder.Append(':')
        [void]$builder.Append($value)
        [void]$builder.Append(';')
    }
    return Get-CockpitSha256 -Bytes ([Text.Encoding]::UTF8.GetBytes($builder.ToString()))
}

function Read-CockpitAccount {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $source = Read-CockpitDocument -Path $Path
    $document = @($source.Document)
    if ($document.Count -ne 1) {
        throw 'Cockpit account file must contain exactly one account.'
    }
    if ($null -eq $document[0] -or $document[0] -isnot [psobject]) {
        throw 'Cockpit account entry must be a JSON object.'
    }

    $validated = Assert-CockpitAccount -Account $document[0]
    return [pscustomobject]@{
        Path = $source.Path
        RawBytes = $source.RawBytes
        RawHash = $source.RawHash
        Document = $document
        Account = $document[0]
        AccessExpiryUtc = $validated.AccessExpiryUtc
        LastRefreshUtc = $validated.LastRefreshUtc
    }
}

function New-CockpitPrivateFileSystemRule {
    param(
        [Parameter(Mandatory)][Security.Principal.SecurityIdentifier]$Identity,
        [switch]$Directory
    )

    if ($Directory) {
        return New-Object Security.AccessControl.FileSystemAccessRule(
            $Identity,
            [Security.AccessControl.FileSystemRights]::FullControl,
            [Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit',
            [Security.AccessControl.PropagationFlags]::None,
            [Security.AccessControl.AccessControlType]::Allow
        )
    }

    return New-Object Security.AccessControl.FileSystemAccessRule(
        $Identity,
        [Security.AccessControl.FileSystemRights]::FullControl,
        [Security.AccessControl.AccessControlType]::Allow
    )
}

function Set-CockpitPrivateDirectoryAcl {
    param([Parameter(Mandatory)][string]$Path)

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    $acl.AddAccessRule((New-CockpitPrivateFileSystemRule -Identity $identity -Directory))
    (Get-Item -LiteralPath $Path -ErrorAction Stop).SetAccessControl($acl)
}

function Set-CockpitPrivateFileAcl {
    param([Parameter(Mandatory)][string]$Path)

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl = New-Object Security.AccessControl.FileSecurity
    $acl.SetAccessRuleProtection($true, $false)
    $acl.AddAccessRule((New-CockpitPrivateFileSystemRule -Identity $identity))
    (Get-Item -LiteralPath $Path -ErrorAction Stop).SetAccessControl($acl)
}

function New-CockpitBridgeAuthFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Account,
        [Parameter(Mandatory)][string]$RuntimeDirectory
    )

    if (-not [IO.Path]::IsPathRooted($RuntimeDirectory)) {
        throw 'Runtime auth directory must be absolute.'
    }
    [void](Assert-CockpitAccount -Account $Account)

    [void][IO.Directory]::CreateDirectory($RuntimeDirectory)
    Set-CockpitPrivateDirectoryAcl -Path $RuntimeDirectory

    $authPath = Join-Path $RuntimeDirectory ("auth-{0}.json" -f [guid]::NewGuid().ToString('N'))
    $auth = [ordered]@{
        auth_mode = 'chatgpt'
        tokens = [ordered]@{
            id_token = [string]$Account.id_token
            access_token = [string]$Account.access_token
            refresh_token = [string]$Account.refresh_token
            account_id = [string]$Account.account_id
        }
        last_refresh = [string]$Account.last_refresh
    }

    try {
        $json = ConvertTo-Json -InputObject $auth -Depth 6
        [IO.File]::WriteAllText($authPath, "$json`n", (New-Object Text.UTF8Encoding($false)))
        Set-CockpitPrivateFileAcl -Path $authPath
        return [IO.Path]::GetFullPath($authPath)
    }
    catch {
        if ([IO.File]::Exists($authPath)) {
            [IO.File]::Delete($authPath)
        }
        throw 'Could not create the restricted runtime auth file.'
    }
}

function Test-CockpitManagedAuthFileName {
    param([Parameter(Mandatory)][string]$Path)

    return [IO.Path]::GetFileName($Path) -match '^auth-[0-9a-fA-F]{32}\.json$'
}

function Remove-CockpitBridgeAuthFile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-CockpitManagedAuthFileName -Path $Path)) {
        throw 'Refusing to remove a file that is not a managed runtime auth file.'
    }
    if ([IO.File]::Exists($Path)) {
        [IO.File]::Delete($Path)
    }
}

function Remove-CockpitRuntimeAuthFiles {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RuntimeDirectory,
        [string]$Except
    )

    if (-not [IO.Directory]::Exists($RuntimeDirectory)) {
        return
    }

    $exceptFullPath = $null
    if (-not [string]::IsNullOrWhiteSpace($Except)) {
        $exceptFullPath = [IO.Path]::GetFullPath($Except)
    }

    foreach ($file in [IO.Directory]::EnumerateFiles($RuntimeDirectory, 'auth-*.json', [IO.SearchOption]::TopDirectoryOnly)) {
        if (-not (Test-CockpitManagedAuthFileName -Path $file)) {
            continue
        }
        if ($null -ne $exceptFullPath -and [IO.Path]::GetFullPath($file) -ceq $exceptFullPath) {
            continue
        }
        [IO.File]::Delete($file)
    }
}

function Read-CockpitBridgeAuth {
    param([Parameter(Mandatory)][string]$Path)

    if (-not [IO.File]::Exists($Path)) {
        throw 'Runtime auth file disappeared before refresh state could be inspected.'
    }

    try {
        $text = (New-Object Text.UTF8Encoding($false, $true)).GetString([IO.File]::ReadAllBytes($Path))
        $auth = ConvertFrom-CockpitJson -Text $text
    }
    catch {
        throw 'Runtime auth file is not valid JSON after bridge execution.'
    }

    if ($null -eq $auth -or
        $auth.PSObject.Properties.Name -notcontains 'tokens' -or
        $null -eq $auth.tokens -or
        $auth.PSObject.Properties.Name -notcontains 'last_refresh') {
        throw 'Runtime auth file does not contain the required bridge token structure.'
    }

    $candidate = [pscustomobject]@{
        id_token = $auth.tokens.id_token
        access_token = $auth.tokens.access_token
        refresh_token = $auth.tokens.refresh_token
        account_id = $auth.tokens.account_id
        last_refresh = $auth.last_refresh
    }
    [void](Assert-CockpitAccount -Account $candidate)
    return $candidate
}

function Move-CockpitFileAtomically {
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination
    )

    if (-not ('GptToImage.CockpitNativeFile' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace GptToImage {
    public static class CockpitNativeFile {
        private const int MOVEFILE_REPLACE_EXISTING = 0x1;
        private const int MOVEFILE_WRITE_THROUGH = 0x8;

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool MoveFileEx(string existingPath, string newPath, int flags);

        public static void Replace(string source, string destination) {
            if (!MoveFileEx(source, destination, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
                throw new Win32Exception(Marshal.GetLastWin32Error(), "Atomic Cockpit file replacement failed.");
            }
        }
    }
}
'@
    }

    [GptToImage.CockpitNativeFile]::Replace($Source, $Destination)
}

function Get-CockpitAccountKey {
    param([Parameter(Mandatory)][string]$AccountId)

    return Get-CockpitSha256 -Bytes ([Text.Encoding]::UTF8.GetBytes($AccountId))
}

function Get-CockpitSourceMutexName {
    param([Parameter(Mandatory)][string]$SourcePath)

    $normalized = [IO.Path]::GetFullPath($SourcePath).ToLowerInvariant()
    $hash = Get-CockpitSha256 -Bytes ([Text.Encoding]::UTF8.GetBytes($normalized))
    return "Local\gpttoimage-cockpit-file-$hash"
}

function Update-CockpitAccountEntryFromBridgeAuth {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$AccountKey,
        [Parameter(Mandatory)][ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$OriginalFingerprint,
        [Parameter(Mandatory)][string]$BridgeAuthPath
    )

    if (-not [IO.Path]::IsPathRooted($SourcePath)) {
        throw 'Cockpit source path must be absolute.'
    }

    $normalizedKey = $AccountKey.ToUpperInvariant()
    $normalizedFingerprint = $OriginalFingerprint.ToUpperInvariant()
    $refreshed = Read-CockpitBridgeAuth -Path $BridgeAuthPath
    $refreshedValidated = Assert-CockpitAccount -Account $refreshed
    if ((Get-CockpitAccountKey -AccountId $refreshedValidated.AccessAccountId) -cne $normalizedKey) {
        throw 'Refreshed authentication does not match the selected account.'
    }

    $refreshedFingerprint = Get-CockpitAccountFingerprint -Account $refreshed
    if ($refreshedFingerprint -ceq $normalizedFingerprint) {
        return [pscustomobject]@{ Status = 'Unchanged' }
    }

    $mutex = New-Object Threading.Mutex($false, (Get-CockpitSourceMutexName -SourcePath $SourcePath))
    $lockTaken = $false
    $temporaryPath = $null
    try {
        try {
            $lockTaken = $mutex.WaitOne([TimeSpan]::FromMinutes(10))
        }
        catch [Threading.AbandonedMutexException] {
            $lockTaken = $true
        }
        if (-not $lockTaken) {
            throw 'Timed out waiting to update the Cockpit account source.'
        }

        try {
            $latest = Read-CockpitDocument -Path $SourcePath
        }
        catch {
            return [pscustomobject]@{ Status = 'SkippedSourceChanged' }
        }

        $matches = New-Object System.Collections.Generic.List[object]
        foreach ($entry in @($latest.Document)) {
            try {
                if ($null -eq $entry -or $entry -isnot [psobject]) { continue }
                $validated = Assert-CockpitAccount -Account $entry
                if ((Get-CockpitAccountKey -AccountId $validated.AccessAccountId) -ceq $normalizedKey) {
                    [void]$matches.Add($entry)
                }
            }
            catch {
                continue
            }
        }

        if ($matches.Count -ne 1) {
            return [pscustomobject]@{ Status = 'SkippedSourceChanged' }
        }

        $target = $matches[0]
        if ((Get-CockpitAccountFingerprint -Account $target) -cne $normalizedFingerprint) {
            return [pscustomobject]@{ Status = 'SkippedSourceChanged' }
        }

        foreach ($field in @('id_token', 'access_token', 'refresh_token', 'account_id', 'last_refresh')) {
            $target.$field = [string]$refreshed.$field
        }

        $parent = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($SourcePath))
        $leaf = [IO.Path]::GetFileName($SourcePath)
        $temporaryPath = Join-Path $parent ("{0}.cockpit-write-{1}.tmp" -f $leaf, [guid]::NewGuid().ToString('N'))
        $json = ConvertTo-Json -InputObject @($latest.Document) -Depth 20
        [IO.File]::WriteAllText($temporaryPath, "$json`n", (New-Object Text.UTF8Encoding($false)))
        Move-CockpitFileAtomically -Source $temporaryPath -Destination $SourcePath
        $temporaryPath = $null
        return [pscustomobject]@{ Status = 'Updated' }
    }
    finally {
        if ($temporaryPath -and [IO.File]::Exists($temporaryPath)) {
            [IO.File]::Delete($temporaryPath)
        }
        if ($lockTaken) {
            $mutex.ReleaseMutex()
        }
        $mutex.Dispose()
    }
}

function Update-CockpitAccountFromBridgeAuth {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$CockpitPath,
        [Parameter(Mandatory)][ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$OriginalHash,
        [Parameter(Mandatory)]$OriginalDocument,
        [Parameter(Mandatory)][string]$BridgeAuthPath
    )

    if (-not [IO.Path]::IsPathRooted($CockpitPath)) {
        throw 'Cockpit account path must be absolute.'
    }
    if (-not [IO.File]::Exists($CockpitPath)) {
        throw 'Cockpit account file disappeared before refresh state could be saved.'
    }

    $currentHash = Get-CockpitSha256 -Bytes ([IO.File]::ReadAllBytes($CockpitPath))
    if ($currentHash -cne $OriginalHash.ToUpperInvariant()) {
        return [pscustomobject]@{ Status = 'SkippedSourceChanged' }
    }

    $document = @($OriginalDocument)
    if ($document.Count -ne 1 -or $null -eq $document[0]) {
        throw 'Original Cockpit document must contain exactly one account.'
    }

    $refreshed = Read-CockpitBridgeAuth -Path $BridgeAuthPath
    $account = $document[0]
    $changed = $false
    foreach ($field in @('id_token', 'access_token', 'refresh_token', 'account_id', 'last_refresh')) {
        if ([string]$account.$field -cne [string]$refreshed.$field) {
            $changed = $true
            break
        }
    }

    if (-not $changed) {
        return [pscustomobject]@{ Status = 'Unchanged' }
    }

    foreach ($field in @('id_token', 'access_token', 'refresh_token', 'account_id', 'last_refresh')) {
        $account.$field = [string]$refreshed.$field
    }

    $parent = [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($CockpitPath))
    $leaf = [IO.Path]::GetFileName($CockpitPath)
    $temporaryPath = Join-Path $parent ("{0}.cockpit-write-{1}.tmp" -f $leaf, [guid]::NewGuid().ToString('N'))
    try {
        $json = ConvertTo-Json -InputObject $document -Depth 20
        [IO.File]::WriteAllText($temporaryPath, "$json`n", (New-Object Text.UTF8Encoding($false)))

        $secondHash = Get-CockpitSha256 -Bytes ([IO.File]::ReadAllBytes($CockpitPath))
        if ($secondHash -cne $OriginalHash.ToUpperInvariant()) {
            return [pscustomobject]@{ Status = 'SkippedSourceChanged' }
        }

        Move-CockpitFileAtomically -Source $temporaryPath -Destination $CockpitPath
        return [pscustomobject]@{ Status = 'Updated' }
    }
    finally {
        if ([IO.File]::Exists($temporaryPath)) {
            [IO.File]::Delete($temporaryPath)
        }
    }
}

function ConvertTo-CockpitProcessArgument {
    param([AllowEmptyString()][string]$Argument)

    if ($Argument.Length -gt 0 -and $Argument -notmatch '[\s"]') {
        return $Argument
    }

    $builder = New-Object Text.StringBuilder
    [void]$builder.Append('"')
    $backslashes = 0
    foreach ($character in $Argument.ToCharArray()) {
        if ($character -eq '\') {
            $backslashes++
            continue
        }

        if ($character -eq '"') {
            if ($backslashes -gt 0) {
                [void]$builder.Append((('\' * ($backslashes * 2)) -join ''))
            }
            [void]$builder.Append('\"')
            $backslashes = 0
            continue
        }

        if ($backslashes -gt 0) {
            [void]$builder.Append((('\' * $backslashes) -join ''))
            $backslashes = 0
        }
        [void]$builder.Append($character)
    }

    if ($backslashes -gt 0) {
        [void]$builder.Append((('\' * ($backslashes * 2)) -join ''))
    }
    [void]$builder.Append('"')
    return $builder.ToString()
}

function Protect-CockpitDiagnosticText {
    param(
        [AllowEmptyString()][string]$Text,
        [string[]]$SecretValues
    )

    $safe = [string]$Text
    foreach ($secret in @($SecretValues)) {
        if (-not [string]::IsNullOrWhiteSpace($secret)) {
            $safe = $safe.Replace($secret, '[REDACTED]')
        }
    }
    $safe = [regex]::Replace($safe, '(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]+', '[REDACTED_JWT]')
    return $safe
}

function Assert-CockpitImageArguments {
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [Parameter(Mandatory)][string]$Out,
        [Parameter(Mandatory)][string]$Size,
        [Parameter(Mandatory)][string]$Quality,
        [string[]]$Reference
    )

    if ([string]::IsNullOrWhiteSpace($Prompt)) {
        throw 'Prompt must be a non-empty string.'
    }
    if (-not [IO.Path]::IsPathRooted($Out)) {
        throw 'Out must be an absolute PNG path.'
    }
    if ([IO.Path]::GetExtension($Out) -ine '.png') {
        throw 'Out must use the .png extension.'
    }
    if ($Size -notin @('1024x1024', '1024x1536', '1536x1024', 'auto')) {
        throw 'Size must be 1024x1024, 1024x1536, 1536x1024, or auto.'
    }
    if ($Quality -notin @('low', 'medium', 'high', 'auto')) {
        throw 'Quality must be low, medium, high, or auto.'
    }

    $references = @($Reference)
    if ($references.Count -gt 8) {
        throw 'Reference accepts at most eight items.'
    }
    foreach ($item in $references) {
        if ([string]::IsNullOrWhiteSpace($item)) {
            throw 'Reference values must be non-empty.'
        }
        if ($item -match '^(?i:https://|http://|data:)') {
            continue
        }
        if (-not [IO.Path]::IsPathRooted($item)) {
            throw 'Local Reference values must be absolute paths.'
        }
        if (-not [IO.File]::Exists($item)) {
            throw 'A local Reference file was not found.'
        }
    }
}

function Get-CockpitAccountMutexName {
    param([Parameter(Mandatory)][ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$AccountKey)

    return "Local\gpttoimage-account-$($AccountKey.ToUpperInvariant())"
}

function Get-CockpitImageOutputMutexName {
    param([Parameter(Mandatory)][string]$Out)

    if (-not [IO.Path]::IsPathRooted($Out)) {
        throw 'Out must be an absolute PNG path.'
    }
    $normalized = [IO.Path]::GetFullPath($Out).ToUpperInvariant()
    $hash = Get-CockpitSha256 -Bytes ([Text.Encoding]::UTF8.GetBytes($normalized))
    return "Local\gpttoimage-output-$hash"
}

function Enter-CockpitImageOutputLease {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Out,
        [Parameter(Mandatory)][DateTimeOffset]$Deadline
    )

    $fullOut = [IO.Path]::GetFullPath($Out)
    $mutex = New-Object Threading.Mutex($false, (Get-CockpitImageOutputMutexName -Out $fullOut))
    $lockTaken = $false
    $leaseTransferred = $false
    try {
        $remaining = $Deadline - [DateTimeOffset]::UtcNow
        if ($remaining -gt [TimeSpan]::Zero) {
            try {
                $lockTaken = $mutex.WaitOne($remaining)
            }
            catch [Threading.AbandonedMutexException] {
                $lockTaken = $true
            }
        }
        if (-not $lockTaken) {
            throw 'Timed out waiting for another image request using the same output path.'
        }
        if ([IO.File]::Exists($fullOut)) {
            throw 'Output already exists; use a new PNG path.'
        }
        $leaseTransferred = $true
        return [pscustomobject]@{
            Mutex = $mutex
            Path = $fullOut
        }
    }
    finally {
        if (-not $leaseTransferred) {
            if ($lockTaken) { $mutex.ReleaseMutex() }
            $mutex.Dispose()
        }
    }
}

function Exit-CockpitImageOutputLease {
    param($Lease)

    if ($null -eq $Lease -or $null -eq $Lease.Mutex) { return }
    try {
        $Lease.Mutex.ReleaseMutex()
    }
    finally {
        $Lease.Mutex.Dispose()
    }
}

function Test-CockpitPathInsideDirectory {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Directory
    )

    $fullPath = [IO.Path]::GetFullPath($Path)
    $fullDirectory = [IO.Path]::GetFullPath($Directory)
    $prefix = $fullDirectory.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    return $fullPath.Equals($fullDirectory, [StringComparison]::OrdinalIgnoreCase) -or
        $fullPath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
}

function Get-CockpitBridgeWorkingDirectory {
    param(
        [Parameter(Mandatory)][string]$BridgeCliPath,
        [string[]]$Reference
    )

    $localReferences = @($Reference | Where-Object { $_ -notmatch '^(?i:https://|http://|data:)' })
    if ($localReferences.Count -eq 0) {
        return [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($BridgeCliPath))
    }

    $fullReferences = @($localReferences | ForEach-Object { [IO.Path]::GetFullPath($_) })
    $filesystemRoot = [IO.Path]::GetPathRoot($fullReferences[0])
    foreach ($path in $fullReferences) {
        if ([IO.Path]::GetPathRoot($path) -ine $filesystemRoot) {
            throw 'Local references must be on the same filesystem root.'
        }
    }

    $commonDirectory = [IO.Path]::GetDirectoryName($fullReferences[0])
    while (@($fullReferences | Where-Object { -not (Test-CockpitPathInsideDirectory -Path $_ -Directory $commonDirectory) }).Count -gt 0) {
        $parent = [IO.Directory]::GetParent($commonDirectory)
        if ($null -eq $parent) {
            throw 'Could not determine a common directory for local references.'
        }
        $commonDirectory = $parent.FullName
    }
    return $commonDirectory
}

function Invoke-CockpitBridgeProcess {
    param(
        [Parameter(Mandatory)][string]$NodePath,
        [Parameter(Mandatory)][string]$BridgeCliPath,
        [Parameter(Mandatory)][string]$AuthPath,
        [Parameter(Mandatory)][string]$Prompt,
        [Parameter(Mandatory)][string]$Out,
        [Parameter(Mandatory)][string]$Size,
        [Parameter(Mandatory)][string]$Quality,
        [string[]]$Reference
    )

    $arguments = New-Object System.Collections.Generic.List[string]
    foreach ($value in @($BridgeCliPath, 'image', '-', '--out', $Out, '--size', $Size, '--quality', $Quality)) {
        [void]$arguments.Add($value)
    }
    foreach ($item in @($Reference)) {
        [void]$arguments.Add('--ref')
        [void]$arguments.Add($item)
    }

    $startInfo = New-Object Diagnostics.ProcessStartInfo
    $startInfo.FileName = $NodePath
    $startInfo.Arguments = (@($arguments | ForEach-Object { ConvertTo-CockpitProcessArgument -Argument $_ }) -join ' ')
    $startInfo.WorkingDirectory = Get-CockpitBridgeWorkingDirectory -BridgeCliPath $BridgeCliPath -Reference $Reference
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = New-Object Text.UTF8Encoding($false)
    $startInfo.StandardErrorEncoding = New-Object Text.UTF8Encoding($false)
    [void]$startInfo.EnvironmentVariables
    $childEnvironment = $startInfo.EnvironmentVariables
    $currentEnvironment = [Environment]::GetEnvironmentVariables()
    foreach ($name in $currentEnvironment.Keys) {
        $childEnvironment.Remove([string]$name)
        $childEnvironment.Add([string]$name, [string]$currentEnvironment[$name])
    }
    $childEnvironment.Remove('CHATGPT_BRIDGE_AUTH_FILE')
    $childEnvironment.Add('CHATGPT_BRIDGE_AUTH_FILE', $AuthPath)

    $process = New-Object Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) {
            throw 'Bridge process did not start.'
        }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.Write($Prompt)
        $process.StandardInput.Close()
        $process.WaitForExit()
        $stdout = $stdoutTask.GetAwaiter().GetResult()
        $stderr = $stderrTask.GetAwaiter().GetResult()
        return [pscustomobject]@{
            ExitCode = $process.ExitCode
            Stdout = $stdout
            Stderr = $stderr
        }
    }
    finally {
        $process.Dispose()
    }
}

function Invoke-CockpitSelectedAccountImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [Parameter(Mandatory)][string]$Out,
        [string]$Size = '1024x1024',
        [string]$Quality = 'high',
        [Alias('References')][string[]]$Reference = @(),
        [Parameter(Mandatory)]$Candidate,
        [Parameter(Mandatory)][string]$RuntimeRoot,
        [Parameter(Mandatory)][string]$NodePath,
        [Parameter(Mandatory)][string]$BridgeCliPath
    )

    Assert-CockpitImageArguments -Prompt $Prompt -Out $Out -Size $Size -Quality $Quality -Reference $Reference
    if (-not [IO.Path]::IsPathRooted($RuntimeRoot)) {
        throw 'RuntimeRoot must be absolute.'
    }
    if (-not [IO.File]::Exists($NodePath)) {
        throw 'NodePath was not found.'
    }
    if (-not [IO.File]::Exists($BridgeCliPath)) {
        throw 'BridgeCliPath was not found.'
    }
    foreach ($property in @('Account', 'AccountKey', 'SourcePath', 'OriginalFingerprint')) {
        if ($Candidate.PSObject.Properties.Name -notcontains $property) {
            throw 'Selected account candidate is incomplete.'
        }
    }
    if ([string]$Candidate.AccountKey -notmatch '^[0-9A-Fa-f]{64}$') {
        throw 'Selected account key is invalid.'
    }
    if ([string]$Candidate.OriginalFingerprint -notmatch '^[0-9A-Fa-f]{64}$') {
        throw 'Selected account fingerprint is invalid.'
    }
    if (-not [IO.Path]::IsPathRooted([string]$Candidate.SourcePath)) {
        throw 'Selected account source path is invalid.'
    }
    [void](Assert-CockpitAccount -Account $Candidate.Account)

    $selectedRuntime = Join-Path ([IO.Path]::GetFullPath($RuntimeRoot)) ([string]$Candidate.AccountKey).ToUpperInvariant()
    $authPath = $null
    $outputLease = $null
    try {
        $outputLease = Enter-CockpitImageOutputLease -Out $Out -Deadline ([DateTimeOffset]::UtcNow.AddMinutes(10))
        Remove-CockpitRuntimeAuthFiles -RuntimeDirectory $selectedRuntime
        $authPath = New-CockpitBridgeAuthFile -Account $Candidate.Account -RuntimeDirectory $selectedRuntime
        $secretValues = @(
            [string]$Candidate.Account.id_token,
            [string]$Candidate.Account.access_token,
            [string]$Candidate.Account.refresh_token,
            [string]$Candidate.Account.account_id,
            [string]$Candidate.AccountKey,
            [string]$Candidate.SourcePath,
            [string]$selectedRuntime,
            [string]$authPath
        )
        if ($Candidate.Account.PSObject.Properties.Name -contains 'email') {
            $secretValues += [string]$Candidate.Account.email
        }

        $processResult = Invoke-CockpitBridgeProcess `
            -NodePath $NodePath `
            -BridgeCliPath $BridgeCliPath `
            -AuthPath $authPath `
            -Prompt $Prompt `
            -Out ([IO.Path]::GetFullPath($Out)) `
            -Size $Size `
            -Quality $Quality `
            -Reference $Reference

        $refreshed = Read-CockpitBridgeAuth -Path $authPath
        $secretValues += @(
            [string]$refreshed.id_token,
            [string]$refreshed.access_token,
            [string]$refreshed.refresh_token,
            [string]$refreshed.account_id
        )
        $authUpdate = Update-CockpitAccountEntryFromBridgeAuth `
            -SourcePath ([string]$Candidate.SourcePath) `
            -AccountKey ([string]$Candidate.AccountKey) `
            -OriginalFingerprint ([string]$Candidate.OriginalFingerprint) `
            -BridgeAuthPath $authPath

        if ($processResult.ExitCode -ne 0) {
            $diagnostic = Protect-CockpitDiagnosticText -Text (($processResult.Stderr + "`n" + $processResult.Stdout).Trim()) -SecretValues $secretValues
            if ($diagnostic.Length -gt 1000) { $diagnostic = $diagnostic.Substring(0, 1000) }
            throw "Bridge image command failed with exit code $($processResult.ExitCode): $diagnostic"
        }

        try {
            $result = $processResult.Stdout.Trim() | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            throw 'Bridge image command returned invalid JSON.'
        }
        if ($null -eq $result -or -not [bool]$result.ok) {
            throw 'Bridge image command did not report success.'
        }
        if (-not [IO.File]::Exists([IO.Path]::GetFullPath($Out))) {
            throw 'Bridge reported success but the output PNG was not created.'
        }
        $result | Add-Member -NotePropertyName auth_update -NotePropertyValue $authUpdate.Status -Force
        return $result
    }
    finally {
        if ($authPath -and [IO.File]::Exists($authPath)) {
            Remove-CockpitBridgeAuthFile -Path $authPath
        }
        if ($null -ne $outputLease) {
            Exit-CockpitImageOutputLease -Lease $outputLease
        }
    }
}

function Invoke-CockpitBridgeChatProcess {
    param(
        [Parameter(Mandatory)][string]$NodePath,
        [Parameter(Mandatory)][string]$BridgeCliPath,
        [Parameter(Mandatory)][string]$AuthPath,
        [Parameter(Mandatory)][string]$Prompt,
        [string]$System,
        [string]$Model
    )

    $arguments = @($BridgeCliPath, 'chat', '-', '--json', '--no-stream')
    $job = [ordered]@{ prompt = $Prompt }
    if (-not [string]::IsNullOrWhiteSpace($System)) { $job.system = $System }
    if (-not [string]::IsNullOrWhiteSpace($Model)) { $job.model = $Model }
    $stdinJson = ConvertTo-Json -InputObject $job -Depth 6 -Compress

    $startInfo = New-Object Diagnostics.ProcessStartInfo
    $startInfo.FileName = $NodePath
    $startInfo.Arguments = (@($arguments | ForEach-Object { ConvertTo-CockpitProcessArgument -Argument $_ }) -join ' ')
    $startInfo.WorkingDirectory = Get-CockpitBridgeWorkingDirectory -BridgeCliPath $BridgeCliPath -Reference @()
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.StandardOutputEncoding = New-Object Text.UTF8Encoding($false)
    $startInfo.StandardErrorEncoding = New-Object Text.UTF8Encoding($false)
    [void]$startInfo.EnvironmentVariables
    $childEnvironment = $startInfo.EnvironmentVariables
    $currentEnvironment = [Environment]::GetEnvironmentVariables()
    foreach ($name in $currentEnvironment.Keys) {
        $childEnvironment.Remove([string]$name)
        $childEnvironment.Add([string]$name, [string]$currentEnvironment[$name])
    }
    $childEnvironment.Remove('CHATGPT_BRIDGE_AUTH_FILE')
    $childEnvironment.Add('CHATGPT_BRIDGE_AUTH_FILE', $AuthPath)

    $process = New-Object Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) { throw 'Bridge process did not start.' }
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.WriteLine($stdinJson)
        $process.StandardInput.Close()
        $process.WaitForExit()
        return [pscustomobject]@{
            ExitCode = $process.ExitCode
            Stdout = $stdoutTask.GetAwaiter().GetResult()
            Stderr = $stderrTask.GetAwaiter().GetResult()
        }
    }
    finally {
        $process.Dispose()
    }
}

function Invoke-CockpitSelectedAccountChat {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [string]$System,
        [string]$Model,
        [Parameter(Mandatory)]$Candidate,
        [Parameter(Mandatory)][string]$RuntimeRoot,
        [Parameter(Mandatory)][string]$NodePath,
        [Parameter(Mandatory)][string]$BridgeCliPath
    )

    if ([string]::IsNullOrWhiteSpace($Prompt)) { throw 'Chat prompt must not be empty.' }
    if (-not [IO.Path]::IsPathRooted($RuntimeRoot)) { throw 'RuntimeRoot must be absolute.' }
    if (-not [IO.File]::Exists($NodePath)) { throw 'NodePath was not found.' }
    if (-not [IO.File]::Exists($BridgeCliPath)) { throw 'BridgeCliPath was not found.' }
    foreach ($property in @('Account', 'AccountKey', 'SourcePath', 'OriginalFingerprint')) {
        if ($Candidate.PSObject.Properties.Name -notcontains $property) {
            throw 'Selected account candidate is incomplete.'
        }
    }
    if ([string]$Candidate.AccountKey -notmatch '^[0-9A-Fa-f]{64}$') {
        throw 'Selected account key is invalid.'
    }
    if ([string]$Candidate.OriginalFingerprint -notmatch '^[0-9A-Fa-f]{64}$') {
        throw 'Selected account fingerprint is invalid.'
    }
    if (-not [IO.Path]::IsPathRooted([string]$Candidate.SourcePath)) {
        throw 'Selected account source path is invalid.'
    }
    [void](Assert-CockpitAccount -Account $Candidate.Account)

    $selectedRuntime = Join-Path ([IO.Path]::GetFullPath($RuntimeRoot)) ([string]$Candidate.AccountKey).ToUpperInvariant()
    $authPath = $null
    try {
        Remove-CockpitRuntimeAuthFiles -RuntimeDirectory $selectedRuntime
        $authPath = New-CockpitBridgeAuthFile -Account $Candidate.Account -RuntimeDirectory $selectedRuntime
        $secretValues = @(
            [string]$Candidate.Account.id_token,
            [string]$Candidate.Account.access_token,
            [string]$Candidate.Account.refresh_token,
            [string]$Candidate.Account.account_id,
            [string]$Candidate.AccountKey,
            [string]$Candidate.SourcePath,
            [string]$selectedRuntime,
            [string]$authPath
        )
        if ($Candidate.Account.PSObject.Properties.Name -contains 'email') {
            $secretValues += [string]$Candidate.Account.email
        }

        $processResult = Invoke-CockpitBridgeChatProcess `
            -NodePath $NodePath `
            -BridgeCliPath $BridgeCliPath `
            -AuthPath $authPath `
            -Prompt $Prompt `
            -System $System `
            -Model $Model

        $refreshed = Read-CockpitBridgeAuth -Path $authPath
        $secretValues += @(
            [string]$refreshed.id_token,
            [string]$refreshed.access_token,
            [string]$refreshed.refresh_token,
            [string]$refreshed.account_id
        )
        $authUpdate = Update-CockpitAccountEntryFromBridgeAuth `
            -SourcePath ([string]$Candidate.SourcePath) `
            -AccountKey ([string]$Candidate.AccountKey) `
            -OriginalFingerprint ([string]$Candidate.OriginalFingerprint) `
            -BridgeAuthPath $authPath

        if ($processResult.ExitCode -ne 0) {
            $diagnostic = Protect-CockpitDiagnosticText -Text (($processResult.Stderr + "`n" + $processResult.Stdout).Trim()) -SecretValues $secretValues
            if ($diagnostic.Length -gt 1000) { $diagnostic = $diagnostic.Substring(0, 1000) }
            throw "Bridge chat command failed with exit code $($processResult.ExitCode): $diagnostic"
        }

        try {
            $lines = @($processResult.Stdout -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            if ($lines.Count -ne 1) { throw 'unexpected line count' }
            $bridgeResult = $lines[0] | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            throw 'Bridge chat command returned invalid JSON.'
        }
        if ($null -eq $bridgeResult -or -not [bool]$bridgeResult.ok -or $bridgeResult.text -isnot [string]) {
            throw 'Bridge chat command did not report a successful text response.'
        }
        return [pscustomobject]@{
            ok = $true
            content = [string]$bridgeResult.text
            provider = 'chatgpt_bridge'
            model = [string]$bridgeResult.model
            auth_update = $authUpdate.Status
        }
    }
    finally {
        if ($authPath -and [IO.File]::Exists($authPath)) {
            Remove-CockpitBridgeAuthFile -Path $authPath
        }
    }
}

function Invoke-CockpitImage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [Parameter(Mandatory)][string]$Out,
        [string]$Size = '1024x1024',
        [string]$Quality = 'high',
        [Alias('References')][string[]]$Reference = @(),
        [switch]$DryRun,
        [Parameter(Mandatory)][string]$CockpitPath,
        [Parameter(Mandatory)][string]$RuntimeDirectory,
        [Parameter(Mandatory)][string]$NodePath,
        [Parameter(Mandatory)][string]$BridgeCliPath
    )

    Assert-CockpitImageArguments -Prompt $Prompt -Out $Out -Size $Size -Quality $Quality -Reference $Reference
    if (-not [IO.Path]::IsPathRooted($CockpitPath)) {
        throw 'CockpitPath must be absolute.'
    }
    if (-not [IO.Path]::IsPathRooted($RuntimeDirectory)) {
        throw 'RuntimeDirectory must be absolute.'
    }
    if (-not $DryRun) {
        if (-not [IO.File]::Exists($NodePath)) {
            throw 'NodePath was not found.'
        }
        if (-not [IO.File]::Exists($BridgeCliPath)) {
            throw 'BridgeCliPath was not found.'
        }
    }

    $initialSource = Read-CockpitAccount -Path $CockpitPath
    $initialValidated = Assert-CockpitAccount -Account $initialSource.Account
    $requiredAccountKey = Get-CockpitAccountKey -AccountId $initialValidated.AccessAccountId
    $mutex = New-Object Threading.Mutex($false, (Get-CockpitAccountMutexName -AccountKey $requiredAccountKey))
    $lockTaken = $false
    try {
        try {
            $lockTaken = $mutex.WaitOne([TimeSpan]::FromMinutes(10))
        }
        catch [Threading.AbandonedMutexException] {
            $lockTaken = $true
        }
        if (-not $lockTaken) {
            throw 'Timed out waiting for another image request using the same Cockpit file.'
        }

        $source = Read-CockpitAccount -Path $CockpitPath
        $validated = Assert-CockpitAccount -Account $source.Account
        if ((Get-CockpitAccountKey -AccountId $validated.AccessAccountId) -cne $requiredAccountKey) {
            throw 'Selected Cockpit account changed while waiting.'
        }
        if ($DryRun) {
            return [pscustomobject]@{
                ok = $true
                dry_run = $true
                account_count = 1
                access_expires_utc = $source.AccessExpiryUtc.ToString('o')
                source_format = 'cockpit_json_array'
            }
        }
        $candidate = [pscustomobject]@{
            Account = $source.Account
            AccountKey = $requiredAccountKey
            SourcePath = $source.Path
            SourceIndex = 1
            OriginalFingerprint = Get-CockpitAccountFingerprint -Account $source.Account
        }
        return Invoke-CockpitSelectedAccountImage `
            -Prompt $Prompt `
            -Out $Out `
            -Size $Size `
            -Quality $Quality `
            -Reference $Reference `
            -Candidate $candidate `
            -RuntimeRoot $RuntimeDirectory `
            -NodePath $NodePath `
            -BridgeCliPath $BridgeCliPath
    }
    finally {
        if ($lockTaken) {
            $mutex.ReleaseMutex()
        }
        $mutex.Dispose()
    }
}

Export-ModuleMember -Function @(
    'Read-CockpitDocument'
    'Get-CockpitAccountFingerprint'
    'Read-CockpitAccount'
    'ConvertFrom-CockpitJwt'
    'Get-CockpitJwtAccountId'
    'Assert-CockpitAccount'
    'Assert-CockpitImageArguments'
    'Enter-CockpitImageOutputLease'
    'Exit-CockpitImageOutputLease'
    'New-CockpitBridgeAuthFile'
    'Remove-CockpitBridgeAuthFile'
    'Remove-CockpitRuntimeAuthFiles'
    'Update-CockpitAccountEntryFromBridgeAuth'
    'Update-CockpitAccountFromBridgeAuth'
    'Invoke-CockpitSelectedAccountImage'
    'Invoke-CockpitSelectedAccountChat'
    'Invoke-CockpitImage'
)
