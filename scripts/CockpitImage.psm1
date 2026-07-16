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

function Read-CockpitAccount {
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
        $parsed = $rawText | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw 'Cockpit account file must contain valid JSON.'
    }

    $document = @($parsed)
    if ($document.Count -ne 1) {
        throw 'Cockpit account file must contain exactly one account.'
    }
    if ($null -eq $document[0] -or $document[0] -isnot [psobject]) {
        throw 'Cockpit account entry must be a JSON object.'
    }

    $validated = Assert-CockpitAccount -Account $document[0]
    return [pscustomobject]@{
        Path = [IO.Path]::GetFullPath($Path)
        RawBytes = $rawBytes
        RawHash = Get-CockpitSha256 -Bytes $rawBytes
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
        $auth = $text | ConvertFrom-Json -ErrorAction Stop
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

Export-ModuleMember -Function @(
    'Read-CockpitAccount'
    'ConvertFrom-CockpitJwt'
    'Get-CockpitJwtAccountId'
    'Assert-CockpitAccount'
    'New-CockpitBridgeAuthFile'
    'Remove-CockpitBridgeAuthFile'
    'Remove-CockpitRuntimeAuthFiles'
    'Update-CockpitAccountFromBridgeAuth'
)
