Import-Module (Join-Path $PSScriptRoot 'TaskSummary.psm1')
$script:utf8 = [Text.UTF8Encoding]::new($false,$true)
$script:checkout = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))

function Resolve-PrivateLocation([string]$Path) {
    if (![IO.Path]::IsPathFullyQualified($Path) -or $Path -match '(^|[\\/])\.\.?([\\/]|$)|^[\\/]{2}|[\x00-\x1f]' -or
        ($IsWindows -and $Path.Substring(2).Contains(':'))) { throw 'Expected an absolute local handoff path.' }
    $full = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Path))
    if ($full -eq [IO.Path]::GetPathRoot($full)) { throw 'Select a dedicated private folder.' }
    # Check every component, including junctions and dangling links, before use.
    for ($cursor=$full; $cursor; $cursor=[IO.Path]::GetDirectoryName($cursor)) {
        $info = if ([IO.Directory]::Exists($cursor)) { [IO.DirectoryInfo]::new($cursor) } else { [IO.FileInfo]::new($cursor) }
        if ($info.LinkTarget -or ($info.Exists -and ($info.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
            throw 'Redirected handoff paths are not permitted.'
        }
        if ($cursor -eq $script:checkout -or [IO.Path]::Exists([IO.Path]::Combine($cursor,'.git'))) {
            throw 'Private handoff storage must be outside working trees.'
        }
    }
    $full
}

function Get-HandoffDigest([byte[]]$Bytes) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function ConvertTo-HandoffFile([string]$Json) {
    $digest = Get-HandoffDigest $script:utf8.GetBytes($Json)
    '{"sha256":"' + $digest + '","snapshot":' + $Json + '}'
}

function Read-HandoffFile([string]$Path) {
    $path = Resolve-PrivateLocation $Path
    $stream = [IO.File]::OpenRead($path)
    try {
        if (!$stream.Length -or $stream.Length -gt 66560) { throw 'Invalid handoff size.' }
        $bytes = [byte[]]::new($stream.Length)
        $stream.ReadExactly($bytes,0,$bytes.Length)
    } finally { $stream.Dispose() }
    $text = $script:utf8.GetString($bytes)
    # Exact envelope, no ignored extra properties or alternate encodings.
    if ($text -cnotmatch '\A\{"sha256":"[0-9a-f]{64}","snapshot":(\{[^\r\n]*\})\}\z') { throw 'Invalid envelope.' }
    $json = $Matches[1]
    if (![string]::Equals((ConvertTo-HandoffFile $json),$text,[StringComparison]::Ordinal)) { throw 'Invalid digest.' }
    [pscustomobject]@{Snapshot=(ConvertFrom-TaskSummaryJson $json); Digest=(Get-HandoffDigest $bytes)}
}

# Only validated snapshots enter the graph. Use ancestry, never a wall clock or scan order.
function Resolve-HandoffLineage {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Records)

    $nodes = @{}
    $invalid = @{}
    $findings = [Collections.Generic.HashSet[string]]::new()
    foreach ($item in $Records) {
        $id = $item.Snapshot.snapshotId
        if ($item.Digest -cnotmatch '^[a-f0-9]{64}\z') {
            $invalid[$id] = $true
            $null = $findings.Add('InvalidRecord')
        }
        if (!$nodes.ContainsKey($id)) { $nodes[$id] = $item }
        elseif ($nodes[$id].Digest -cne $item.Digest) {
            $invalid[$id] = $true
            $null = $findings.Add('IdCollision')
        }
    }

    $pending = [Collections.Generic.Queue[string]]::new()
    $remaining = @{}
    $children = @{}
    foreach ($id in $nodes.Keys) { $children[$id] = [Collections.Generic.List[string]]::new() }
    foreach ($id in $nodes.Keys) {
        $snapshot = $nodes[$id].Snapshot
        $remaining[$id] = 0
        foreach ($previous in $snapshot.predecessorIds) {
            if (!$nodes.ContainsKey($previous)) {
                $invalid[$id] = $true
                $null = $findings.Add('MissingPredecessor')
                continue
            }
            $parent = $nodes[$previous].Snapshot
            if ($parent.issue -ne $snapshot.issue -or $parent.workerId -cne $snapshot.workerId) {
                $invalid[$id] = $true
                $null = $findings.Add('InvalidPredecessor')
            }
            $children[$previous].Add($id)
            $remaining[$id]++
        }
        if (!$remaining[$id]) { $pending.Enqueue($id) }
    }
    # Invalid parents quarantine their descendants. Cycles and their descendants
    # never reach zero in-degree and cannot supersede a usable ancestor.
    $usable = @{}
    $superseded = @{}
    while ($pending.Count) {
        $id = $pending.Dequeue()
        if (!$invalid[$id]) {
            $usable[$id] = $nodes[$id]
            foreach ($parentId in $nodes[$id].Snapshot.predecessorIds) { $superseded[$parentId] = $true }
        }
        foreach ($child in $children[$id]) {
            if ($invalid[$id]) {
                $invalid[$child] = $true
                $null = $findings.Add('InvalidPredecessor')
            }
            if (--$remaining[$child] -eq 0) { $pending.Enqueue($child) }
        }
    }
    if (@($remaining.Values | Where-Object { $_ -gt 0 }).Count) { $null = $findings.Add('Cycle') }
    $ordered = @($usable.Values | Sort-Object { $_.Snapshot.issue }, { $_.Snapshot.workerId }, { $_.Snapshot.snapshotId })
    $writers = @{}
    $heads = @(foreach ($record in $ordered) {
        if ($superseded[$record.Snapshot.snapshotId]) { continue }
        $key = "$($record.Snapshot.issue)/$($record.Snapshot.workerId)"
        if ($writers[$key]) { $null = $findings.Add('SiblingHeads') }
        $writers[$key] = $true
        $record
    })
    [pscustomobject]@{Heads=$heads; Records=$ordered; Findings=@($findings | Sort-Object)}
}

function Get-TaskHandoff {
    [CmdletBinding()]
    param([string]$Root, [string[]]$File, [string]$ExpectedSnapshotId, [string]$ExpectedDigest)
    if (!$File -and !$Root) { $Root = $env:SWYPETRIS_HANDOFF_ROOT }
    if ([bool]$ExpectedSnapshotId -ne [bool]$ExpectedDigest) { throw 'Receipt requires both snapshot ID and digest.' }
    $findings = [Collections.Generic.List[string]]::new()
    $paths = [Collections.Generic.List[string]]::new()
    if ($Root) {
        $folder = Resolve-PrivateLocation $Root
        try {
            foreach ($path in [IO.Directory]::EnumerateFiles($folder,'*.json',[IO.SearchOption]::TopDirectoryOnly)) {
                $paths.Add($path)
            }
        } catch { $findings.Add('StorageUnavailable') }
    } elseif (!$File) { $findings.Add('StorageUnavailable') }
    foreach ($path in $File) { $paths.Add((Resolve-PrivateLocation $path)) }
    $records = @(foreach ($path in ($paths | Sort-Object -CaseSensitive -Unique)) {
        try { Read-HandoffFile $path }
        catch [IO.IOException] { $findings.Add('StorageUnavailable') }
        catch [UnauthorizedAccessException] { $findings.Add('StorageUnavailable') }
        catch { $findings.Add('InvalidRecord') }
    })
    $state = Resolve-HandoffLineage -Records $records
    $receipt = 'Unconfirmed'
    if ($ExpectedSnapshotId -and @($state.Records | Where-Object {
        $_.Snapshot.snapshotId -ceq $ExpectedSnapshotId -and $_.Digest -ceq $ExpectedDigest
    }).Count -eq 1) { $receipt='ObservedOnThisHost' }
    [pscustomobject]@{
        Heads=$state.Heads; Records=$state.Records; Receipt=$receipt
        Findings=@(($findings.ToArray() + @($state.Findings)) | Sort-Object -Unique)
    }
}

function Complete-HandoffWrite([string]$Temporary,[string]$Target) {
    [IO.File]::Move($Temporary,$Target,$false)
}

function Publish-TaskHandoff {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)]$Snapshot, [string]$Root=$env:SWYPETRIS_HANDOFF_ROOT)

    $folder = Resolve-PrivateLocation $Root
    $json = ConvertTo-TaskSummaryJson $Snapshot
    $record = ConvertFrom-TaskSummaryJson $json
    $bytes = $script:utf8.GetBytes((ConvertTo-HandoffFile $json))
    $digest = Get-HandoffDigest $bytes
    $target = [IO.Path]::Combine($folder,"$($record.snapshotId).json")
    $result = 'Unchanged'
    if ([IO.Directory]::Exists($folder)) {
        $state = Get-TaskHandoff -Root $folder
        if ('IdCollision' -in $state.Findings) { throw 'IdCollision in private storage.' }
        if (@($state.Findings | Where-Object { $_ -ne 'SiblingHeads' }).Count) {
            throw 'Incomplete handoff storage. Resolve diagnostics before publishing.'
        }
        $existing = @($state.Records | Where-Object { $_.Snapshot.snapshotId -ceq $record.snapshotId })
        if ($existing.Count) {
            if ($existing[0].Digest -cne $digest) { throw 'IdCollision. Original preserved.' }
            if ([IO.File]::Exists($target) -and (Read-HandoffFile $target).Digest -cne $digest) {
                throw 'File name collision. Existing file preserved.'
            }
            return [pscustomobject]@{Result=$result;SnapshotId=$record.snapshotId;Digest=$digest;LocalVisible=$true;
                Receipt='Unconfirmed';File=$(if ([IO.File]::Exists($target)) { $target })}
        }
        $heads = @($state.Heads | Where-Object {
            $_.Snapshot.issue -eq $record.issue -and $_.Snapshot.workerId -ceq $record.workerId
        } | ForEach-Object { $_.Snapshot.snapshotId })
    } else { $heads = @() }
    if (($heads | Sort-Object) -join ',' -cne (($record.predecessorIds | Sort-Object) -join ',')) {
        throw 'Specify every current predecessor for this issue and writer.'
    }
    if (!$PSCmdlet.ShouldProcess("Issue $($record.issue) / $($record.workerId) / $($record.snapshotId)",'Save immutable local handoff')) { return }
    $null = [IO.Directory]::CreateDirectory($folder)
    $null = Resolve-PrivateLocation $folder
    $temp = [IO.Path]::Combine($folder,"$([guid]::NewGuid()).json.tmp")
    $stream = [IO.File]::Open($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try {
        try { $stream.Write($bytes,0,$bytes.Length); $stream.Flush($true) }
        finally { $stream.Dispose() }
        if ((Read-HandoffFile $temp).Digest -cne $digest) { throw 'Staged handoff did not validate.' }
        $null = Resolve-PrivateLocation $target
        try { Complete-HandoffWrite $temp $target; $result='Saved' }
        catch [IO.IOException] { if (![IO.File]::Exists($target)) { throw } }
        if ((Read-HandoffFile $target).Digest -cne $digest) { throw 'IdCollision after rename. Inspect the preserved files.' }
    } finally {
        if ([IO.File]::Exists($temp)) {
            $null = Resolve-PrivateLocation $temp
            [IO.File]::Delete($temp)
        }
    }
    [pscustomobject]@{Result=$result;SnapshotId=$record.snapshotId;Digest=$digest;LocalVisible=$true;Receipt='Unconfirmed';File=$target}
}

Export-ModuleMember -Function Get-TaskHandoff, Publish-TaskHandoff
