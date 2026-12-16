# Advisory context only. No path, permission, check or release decision is trusted on import.
$script:summarySchema = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'task-summary-v1.schema.json'))
$script:maxBytes = 65536

function Assert-JsonShape([System.Text.Json.JsonElement]$Element) {
    switch ($Element.ValueKind) {
        Object {
            $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($entry in $Element.EnumerateObject()) {
                if (!$seen.Add($entry.Name)) { throw 'Duplicate field.' }
                Assert-JsonShape $entry.Value
            }
        }
        Array { foreach ($item in $Element.EnumerateArray()) { Assert-JsonShape $item } }
        String {
            # Check decoded values, including escaped trailing newlines accepted by some regex anchors.
            if ($Element.GetString() -match '[\x00-\x1f\x7f]') { throw 'Control character.' }
        }
    }
}

function Assert-PortableRecord($Record) {
    if ($Record.observedUtc -is [datetime]) {
        $Record.observedUtc = $Record.observedUtc.ToUniversalTime().ToString('o')
    }
    $null = [datetimeoffset]::ParseExact($Record.observedUtc, [string[]]@("yyyy-MM-dd'T'HH:mm:ss.FFFFFFF'Z'","yyyy-MM-dd'T'HH:mm:ss'Z'"),
        [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal)
    if ($Record.issue -eq $Record.parent -or $Record.issue -in $Record.dependencies -or
        $Record.snapshotId -in $Record.predecessorIds) { throw 'Self reference.' }

    # The only variable text belongs to constrained relative ownership and Git refs.
    foreach ($value in @($Record.ownership) + @($Record.branch,$Record.baseRef)) {
        if (!$value) { continue }
        $sensitive = 'gh[pousr]_|github_pat|glpat-|AKIA|password|passwd|secret|credential|bearer|privatekey|keystore|signing[-_./]?key|token'
        $identity = 'serial|emulator-\d+|desktop-|laptop-|device[-_]?id|machine[-_]?id|android[-_]?id'
        $local = '(^|/)(signing/|JAVA_HOME|ANDROID_HOME|ANDROID_SDK_ROOT|USERPROFILE|APPDATA)|[a-f0-9]{16}|[a-z0-9_-]{48,}'
        if ($value -match '\.\.|\.lock$|%' -or $value -match $sensitive -or $value -match $identity -or $value -match $local) {
            throw 'Unsafe path or ref.'
        }
    }
    if ($Record.kind -eq 'Issue') {
        if ($Record.sources.Count) { throw 'Unexpected aggregate.' }
        return
    }
    if (!$Record.sources.Count -or $Record.workerId -ne 'coordinator' -or $null -ne $Record.parent -or
        $Record.checks.Count -or $Record.integrated -or $Record.tested) { throw 'Invalid aggregate.' }
    $writers = @{}
    $ids = @{}
    foreach ($source in $Record.sources) {
        $key = "$($source.issue)/$($source.workerId)"
        if ($source.issue -eq $Record.issue -or $source.snapshotId -eq $Record.snapshotId -or
            $writers[$key] -or $ids[$source.snapshotId]) { throw 'Conflicting aggregate sources.' }
        $writers[$key]=$true
        $ids[$source.snapshotId]=$true
    }
}

function ConvertFrom-TaskSummaryJson {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Json)
    $document = $null
    try {
        if ([Text.Encoding]::UTF8.GetByteCount($Json) -gt $script:maxBytes) { throw 'Oversize.' }
        $document = [System.Text.Json.JsonDocument]::Parse($Json, [System.Text.Json.JsonDocumentOptions]@{MaxDepth=8})
        Assert-JsonShape $document.RootElement
        if (!(Test-Json -Json $Json -Schema $script:summarySchema -ErrorAction Stop)) { throw 'Schema mismatch.' }
        $record = ConvertFrom-Json -InputObject $Json -AsHashtable -Depth 8 -ErrorAction Stop
        Assert-PortableRecord $record
        $record
    } catch { throw 'Invalid portable task summary. Retain the original locally and review the v1 contract.' }
    finally { if ($document) { $document.Dispose() } }
}

function ConvertTo-TaskSummaryJson {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Summary)
    try {
        $json = ConvertTo-Json -InputObject $Summary -Depth 8 -Compress -WarningAction Stop -ErrorAction Stop
        $null = ConvertFrom-TaskSummaryJson -Json $json
        $json
    } catch { throw 'Invalid portable task summary. No context was exported.' }
}

function New-TaskSummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Issue, [Parameter(Mandatory)][string]$WorkerId,
        [Nullable[int]]$Parent, [string[]]$PredecessorIds=@(), [string[]]$Ownership=@(), [int[]]$Dependencies=@(),
        [string]$BaseRef='main', [string]$Branch, [string]$Base, [string]$Tested, [string]$Integrated,
        [Nullable[bool]]$Dirty, [string[]]$Decisions=@(), [string[]]$Risks=@(), [string]$NextStep='Unknown',
        [object[]]$Checks=@()
    )
    $record = [ordered]@{
        schema=1; repository='RoyMatus/Swypetris'; snapshotId=[guid]::NewGuid().ToString('D')
        predecessorIds=$PredecessorIds; observedUtc=[datetime]::UtcNow.ToString('o')
        kind='Issue'; issue=$Issue; parent=$Parent; workerId=$WorkerId
        ownership=$Ownership; dependencies=$Dependencies; baseRef=$BaseRef
        branch=($Branch ? $Branch : $null); base=($Base ? $Base : $null)
        tested=($Tested ? $Tested : $null); integrated=($Integrated ? $Integrated : $null)
        dirty=$Dirty; decisions=$Decisions; risks=$Risks; nextStep=$NextStep; checks=$Checks
        sources=@(); advisoryOnly=$true
    }
    ConvertFrom-TaskSummaryJson (ConvertTo-TaskSummaryJson $record)
}

function New-EpicTaskSummary {
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$Issue, [Parameter(Mandatory)][object[]]$Snapshots,
        [string[]]$PredecessorIds=@(), [string]$NextStep='Inspect')
    $epic = New-TaskSummary -Issue $Issue -WorkerId coordinator -PredecessorIds $PredecessorIds -NextStep $NextStep
    $epic.kind = 'Epic'
    $sources = foreach ($snapshot in $Snapshots) {
        $source = ConvertFrom-TaskSummaryJson (ConvertTo-TaskSummaryJson $snapshot)
        if ($source.kind -cne 'Issue' -or $source.parent -ne $Issue) { throw 'Unexpected epic source.' }
        [pscustomobject][ordered]@{issue=$source.issue; workerId=$source.workerId; snapshotId=$source.snapshotId; nextStep=$source.nextStep}
    }
    $epic.sources = @($sources | Sort-Object issue, workerId, snapshotId)
    ConvertFrom-TaskSummaryJson (ConvertTo-TaskSummaryJson $epic)
}

Export-ModuleMember -Function ConvertFrom-TaskSummaryJson, ConvertTo-TaskSummaryJson, New-TaskSummary, New-EpicTaskSummary
