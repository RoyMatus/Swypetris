BeforeAll {
    Import-Module "$PSScriptRoot/../harness/TaskSummary.psm1" -Force
    $store = "$PSScriptRoot/../harness/HandoffStore.psm1"
    $save = "$PSScriptRoot/../Save-TaskHandoff.ps1"
    Import-Module $store -Force
}
Describe 'A private, immutable handoff' {
    BeforeEach {
        $scope = Join-Path $TestDrive ([guid]::NewGuid().ToString())
        $first = Join-Path $scope 'first'
        $other = Join-Path $scope 'second'
        $a = New-TaskSummary -Issue 41 -WorkerId worker-1
        $b = New-TaskSummary -Issue 41 -WorkerId worker-1 -PredecessorIds $a.snapshotId -NextStep Verify
    }
    It 'never overwrites the same snapshot with different content' {
        $original = Publish-TaskHandoff -Root $first -Snapshot $a
        $hash=(Get-FileHash $original.File).Hash
        $a.nextStep='Complete'
        { Publish-TaskHandoff -Root $first -Snapshot $a } | Should -Throw '*IdCollision*'
        (Get-FileHash $original.File).Hash | Should -BeExactly $hash
    }
    It 'validates before creation and WhatIf never creates a folder' {
        & $save -Snapshot $a -Root $first -WhatIf
        $a.log='private'
        { & $save -Snapshot $a -Root $first } | Should -Throw
        Test-Path $first | Should -BeFalse
    }
    It 'does not create unavailable storage during inspection' {
        $read = Get-TaskHandoff -Root $first
        $read.Findings | Should -Contain StorageUnavailable
        Test-Path $first | Should -BeFalse
    }
    It 'confirms local visibility separately from an explicit reader observation' {
        $pub=& $save -Snapshot $a -Root $first
        $pub.LocalVisible | Should -BeTrue
        $pub.Receipt | Should -Be Unconfirmed
        $again=& $save -Snapshot $a -Root $first
        $again.Result | Should -Be Unchanged
        @(Get-ChildItem $first -Force).Count | Should -Be 1
        $params=@{ExpectedSnapshotId=$a.snapshotId;ExpectedDigest=$pub.Digest}
        (Get-TaskHandoff -Root $other @params).Receipt | Should -Be Unconfirmed
        $read=Get-TaskHandoff -File $pub.File @params
        $read.Receipt | Should -Be ObservedOnThisHost
        $read.Heads[0].Digest | Should -BeExactly $pub.Digest
        $params.ExpectedDigest='f'*64
        (Get-TaskHandoff -File $pub.File @params).Receipt | Should -Be Unconfirmed
    }
    It 'replays manual and folder delivery, in reverse order, despite clock skew' {
        $pub=Publish-TaskHandoff -Root $first -Snapshot $a
        $b.observedUtc='2000-01-01T00:00:00Z'
        $next=Publish-TaskHandoff -Root $first -Snapshot $b
        $null=[IO.Directory]::CreateDirectory($other)
        Copy-Item $next.File $other
        $read=Get-TaskHandoff -Root $other
        $read.Findings | Should -Contain MissingPredecessor
        $read.Heads.Count | Should -Be 0
        $read=Get-TaskHandoff -Root $other -File $pub.File
        $read.Heads[0].Snapshot.snapshotId | Should -Be $b.snapshotId
        Copy-Item $pub.File $other
        $duplicate=Get-TaskHandoff -Root $other -File $pub.File
        $duplicate.Records.Count | Should -Be 2
        $duplicate.Findings.Count | Should -Be 0
        $duplicate.Heads[0].Digest | Should -Be $next.Digest
    }
    It 'quarantines collisions delivered under other names' {
        $pub=Publish-TaskHandoff -Root $first -Snapshot $a
        $a.nextStep='Verify'
        $conflict=Publish-TaskHandoff -Root $other -Snapshot $a
        Copy-Item $conflict.File "$first/copied.json"
        $read=Get-TaskHandoff -Root $first
        $read.Findings | Should -Contain IdCollision
        $read.Heads.Count | Should -Be 0
        @(Get-ChildItem $first).Count | Should -Be 2
    }
    It 'never treats a different snapshot at the publication target as a successful replay' {
        $pub=Publish-TaskHandoff -Root $first -Snapshot $a
        $independent=New-TaskSummary -Issue 42 -WorkerId worker-1
        $wrong=Publish-TaskHandoff -Root $other -Snapshot $independent
        Copy-Item $pub.File "$first/copied.json"
        Copy-Item $wrong.File $pub.File -Force
        { Publish-TaskHandoff -Root $first -Snapshot $a } | Should -Throw '*collision*'
        (Get-FileHash $pub.File).Hash | Should -Be (Get-FileHash $wrong.File).Hash
    }
    It 'resolves a fork only through explicit predecessors and preserves both records' {
        $pub=Publish-TaskHandoff -Root $first -Snapshot $a
        $null=[IO.Directory]::CreateDirectory($other)
        Copy-Item $pub.File $other
        $null=Publish-TaskHandoff -Root $first -Snapshot $b
        $c=New-TaskSummary -Issue 41 -WorkerId worker-1 -PredecessorIds $a.snapshotId
        $fork=Publish-TaskHandoff -Root $other -Snapshot $c
        Copy-Item $fork.File $first
        $read=Get-TaskHandoff -Root $first
        $read.Findings | Should -Contain SiblingHeads
        $read.Heads.Count | Should -Be 2
        $partial=New-TaskSummary -Issue 41 -WorkerId worker-1 -PredecessorIds $b.snapshotId
        { Publish-TaskHandoff -Root $first -Snapshot $partial } | Should -Throw '*predecessor*'
        $resolved=New-TaskSummary -Issue 41 -WorkerId worker-1 -PredecessorIds @($b.snapshotId,$c.snapshotId)
        $null=Publish-TaskHandoff -Root $first -Snapshot $resolved
        $after=Get-TaskHandoff -Root $first
        $after.Records.Count | Should -Be 4
        $after.Heads.Count | Should -Be 1
        $after.Findings.Count | Should -Be 0
    }
    It 'keeps the previous usable record after <_>' -ForEach @('truncation','unsupported','tamper','foreign','invalid UTF8','private field') {
        $pub=Publish-TaskHandoff -Root $first -Snapshot $a
        $next=Publish-TaskHandoff -Root $first -Snapshot $b
        $raw=[IO.File]::ReadAllText($next.File)
        $fault = $_
        switch ($fault) {
            truncation { $raw=$raw.Substring(0,30) }
            tamper { $raw=$raw.Replace('"Verify"','"Complete"') }
            unsupported { $raw=$raw.Replace('"schema":1','"schema":2') }
            foreign { $raw=$raw.Replace('RoyMatus/Swypetris','user/other') }
            'private field' { $raw=$raw.Replace('"schema":1','"schema":1,"serial":"private"') }
        }
        if ($fault -in 'unsupported','foreign','private field') {
            # A matching transport checksum grants no trust to private or foreign data.
            $payload=$raw.Substring($raw.IndexOf('{"schema":')).TrimEnd()
            $payload=$payload.Substring(0,$payload.Length-1)
            $hash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($payload))).ToLowerInvariant()
            $raw='{"sha256":"'+$hash+'","snapshot":'+$payload+'}'
        }
        [IO.File]::WriteAllText($next.File,$raw)
        if ($fault -eq 'invalid UTF8') { [IO.File]::WriteAllBytes($next.File,[byte[]]@(255,254,1)) }
        Set-Content -LiteralPath "$first/ignored.json.tmp" -Value 'partial'
        $read=Get-TaskHandoff -Root $first
        $read.Findings | Should -Contain InvalidRecord
        $read.Heads.Count | Should -Be 1
        $read.Heads[0].Digest | Should -Be $pub.Digest
    }
    It 'recovers through an explicit file when the configured root is unavailable' {
        $pub=Publish-TaskHandoff -Root $first -Snapshot $a
        $read=Get-TaskHandoff -Root $other -File $pub.File
        $read.Findings | Should -Contain StorageUnavailable
        $read.Heads[0].Digest | Should -Be $pub.Digest
    }
    It 'does not execute imported text even with a recomputed checksum' {
        $pub=Publish-TaskHandoff -Root $first -Snapshot $a
        $json=(ConvertTo-TaskSummaryJson $a).Replace('"Unknown"','"$(throw 123)"')
        $hash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($json))).ToLowerInvariant()
        [IO.File]::WriteAllText($pub.File,'{"sha256":"'+$hash+'","snapshot":'+$json+'}')
        $read=Get-TaskHandoff -File $pub.File
        $read.Findings | Should -Contain InvalidRecord
        $read.Records.Count | Should -Be 0
    }
    It 'rejects relative, escaped and in-repository storage' {
        foreach ($path in @('relative',"$first/../other","$PSScriptRoot/inside")) {
            { Publish-TaskHandoff -Root $path -Snapshot $a } | Should -Throw
        }
        Test-Path $first | Should -BeFalse
    }
    It 'rejects redirected ancestors on read and write' {
        $null=[IO.Directory]::CreateDirectory($other)
        $type=if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
        $null=New-Item -ItemType $type -Path $first -Target $other
        try {
            { Publish-TaskHandoff -Root "$first/child" -Snapshot $a } | Should -Throw
            { Get-TaskHandoff -Root $first } | Should -Throw
            @(Get-ChildItem $other).Count | Should -Be 0
        } finally { [IO.Directory]::Delete($first) }
    }
    It 'ignores abandoned staging and never publishes an interrupted rename' {
        $pub=Publish-TaskHandoff -Root $first -Snapshot $a
        Copy-Item $pub.File "$first/abandoned.json.tmp"
        Mock -ModuleName HandoffStore Complete-HandoffWrite { throw 'Interrupted' }
        { Publish-TaskHandoff -Root $first -Snapshot $b } | Should -Throw '*Interrupted*'
        $read=Get-TaskHandoff -Root $first
        $read.Findings.Count | Should -Be 0
        $read.Heads[0].Digest | Should -Be $pub.Digest
        @(Get-ChildItem $first -Force).Count | Should -Be 2
    }
}
