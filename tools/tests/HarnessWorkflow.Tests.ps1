BeforeAll {
    $priorExit=$global:LASTEXITCODE
    $priorState=Get-Variable offlineHarness -Scope Global -ErrorAction SilentlyContinue
    if ($priorState) { $priorValue=$priorState.Value }
    $checkout=Join-Path $TestDrive 'reader'
    $tools=Join-Path $checkout 'tools'
    $null=New-Item -ItemType Directory -Path "$tools/harness" -Force
    Copy-Item "$PSScriptRoot/../harness/*.psm1","$PSScriptRoot/../harness/*.json" "$tools/harness"
    Copy-Item "$PSScriptRoot/../Get-TaskGuidance.ps1","$PSScriptRoot/../Save-TaskHandoff.ps1","$PSScriptRoot/../Verification.psm1" $tools
    Copy-Item "$PSScriptRoot/fixtures/harness/OfflineGraph.psm1" "$tools/GitHub-Api.psm1"
    & git -C $checkout init -q -b main
    & git -C $checkout add -- tools
    & git -C $checkout -c user.email=fixture@example.invalid -c user.name=Fixture -c commit.gpgSign=false commit -qm fixture
    if ($LASTEXITCODE) { throw 'Cannot prepare temporary history.' }
    $sha=& git -C $checkout rev-parse HEAD
    & git -C $checkout update-ref refs/remotes/origin/main $sha
    Import-Module "$tools/harness/TaskSummary.psm1"
    Import-Module "$tools/harness/HandoffStore.psm1"
    $save="$tools/Save-TaskHandoff.ps1"
    function Read-Advice([int]$Number=641,[string]$File,[switch]$Offline) {
        $options=@{Number=$Number;HandoffRoot=$second;Json=$true;Offline=$Offline;Python='no-fixture-interpreter'}
        if ($File) { $options.HandoffFile=$File }
        $json=& "$tools/Get-TaskGuidance.ps1" @options
        Test-Json -Json $json -Schema (Get-Content "$tools/harness/task-guidance-v1.schema.json" -Raw) | Should -BeTrue
        $json | Should -Not -Match 'Do not execute|fixture-secret'
        $json | ConvertFrom-Json -Depth 20
    }
}
AfterAll {
    $prefix=[IO.Path]::GetFullPath($checkout)+[IO.Path]::DirectorySeparatorChar
    Get-Module -All | Where-Object { $_.Path -and $_.Path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) } | Remove-Module -Force
    # Windows marks loose Git objects read-only. Pester owns the directory
    # removal and must be able to delete this fixture after all assertions.
    if ($IsWindows -and $checkout -eq (Join-Path $TestDrive 'reader')) {
        Get-ChildItem -LiteralPath (Join-Path $checkout '.git/objects') -File -Force -Recurse |
            ForEach-Object { $_.IsReadOnly = $false }
    }
    if ($priorState) { $global:offlineHarness=$priorValue }
    else { Remove-Variable offlineHarness -Scope Global -ErrorAction SilentlyContinue }
    $global:LASTEXITCODE=$priorExit
}
Describe 'Recovery through public commands with two independent private folders' {
    BeforeEach {
        $first=Join-Path $TestDrive ('first-'+[guid]::NewGuid())
        $second=Join-Path $TestDrive ('second-'+[guid]::NewGuid())
        $null=New-Item -ItemType Directory $second
        $global:offlineHarness=@{main=$sha;writes=0;boards=0}
        $snapshot=New-TaskSummary -Issue 641 -Parent 640 -WorkerId worker-1 -Base $sha -Tested $sha -Ownership tools/helper.ps1 -NextStep Complete
        $index=(Get-FileHash "$checkout/.git/index").Hash
    }
    AfterEach {
        $global:offlineHarness.writes | Should -Be 0
        (Get-FileHash "$checkout/.git/index").Hash | Should -BeExactly $index
        (& git --no-optional-locks -C $checkout status --porcelain) | Should -BeNullOrEmpty
        (& git -C $checkout rev-parse HEAD) | Should -BeExactly $sha
    }
    It 'keeps one immutable record across delay, manual recovery and duplicate delivery' {
        $null=& $save -Snapshot $snapshot -Root $first -WhatIf
        Test-Path $first | Should -BeFalse
        $sent=& $save -Snapshot $snapshot -Root $first
        $sent.Receipt | Should -BeExactly 'Unconfirmed'
        (& $save -Snapshot $snapshot -Root $first).Result | Should -BeExactly 'Unchanged'
        @(Get-ChildItem $first).Count | Should -Be 1
        (Read-Advice).sources.handoffs.Count | Should -Be 0
        $manual=Read-Advice -File $sent.File
        $manual.coordination.state | Should -BeExactly 'Backlog'
        $manual.coordination.tasks[0].ownedFiles | Should -Contain 'tools/helper.ps1'
        $manual.checks.state | Should -Not -BeIn 'Fresh','Reused'
        $manual.release.gitHub | Should -BeExactly 'Unknown'
        Copy-Item $sent.File $second
        $both=Read-Advice -Number 640 -File $sent.File
        $both.coordination.children -join ',' | Should -BeExactly '641'
        $both.sources.handoffs.Count | Should -Be 1
        $both.coordination.tasks[1].ownedFiles | Should -Contain 'tools/helper.ps1'
        (Get-TaskHandoff -Root $second -File $sent.File).Records.Count | Should -Be 1
    }
    It 'retains a portable interrupted check without trusting missing commits on the reader' {
        $original=Get-Content "$PSScriptRoot/fixtures/harness/standalone-v1.json" -Raw
        $record=ConvertFrom-TaskSummaryJson $original
        $sent=& $save -Snapshot $record -Root $first
        Copy-Item $sent.File $second
        $read=Get-TaskHandoff -Root $second -File $sent.File
        $read.Records.Count | Should -Be 1
        $read.Heads[0].Snapshot.checks[0].outcome | Should -BeExactly 'Interrupted'
        $offline=Read-Advice -Number 41 -Offline
        $offline.gaps | Should -Contain 'ChangedBase'
        $offline.gaps | Should -Contain 'MissingCommit'
        $offline.checks.state | Should -BeExactly 'Unknown'
        $offline.complete | Should -BeFalse
    }
    It 'diagnoses missing history, sibling heads and an overlapping second worker' {
        $sent=& $save -Snapshot $snapshot -Root $first
        $fork=New-TaskSummary -Issue 641 -Parent 640 -WorkerId worker-1 -PredecessorIds $snapshot.snapshotId
        $next=& $save -Snapshot $fork -Root $first
        Copy-Item $next.File $second
        (Read-Advice).gaps | Should -Contain 'HandoffIncomplete'
        Copy-Item $sent.File $second
        $other=Join-Path $TestDrive 'fork'
        $null=New-Item -ItemType Directory $other
        Copy-Item $sent.File $other
        $sibling=New-TaskSummary -Issue 641 -Parent 640 -WorkerId worker-1 -PredecessorIds $snapshot.snapshotId
        $saved=& $save -Snapshot $sibling -Root $other
        Copy-Item $saved.File $second
        (Read-Advice).coordination.conflicts | Should -Contain 'SiblingHeads'
        $join=New-TaskSummary -Issue 641 -Parent 640 -WorkerId worker-1 -PredecessorIds @($fork.snapshotId,$sibling.snapshotId) -Ownership tools/helper.ps1
        $null=& $save -Snapshot $join -Root $second
        (Read-Advice).coordination.conflicts.Count | Should -Be 0
        $worker=New-TaskSummary -Issue 641 -Parent 640 -WorkerId worker-2 -Ownership tools/helper.ps1
        $null=& $save -Snapshot $worker -Root $second
        $view=Read-Advice
        $view.coordination.conflicts | Should -Contain 'OwnershipOverlap'
        $view.coordination.candidates.Count | Should -Be 0
    }
    It 'rejects corrupted delivery and spoofed approval without publishing' {
        $sent=& $save -Snapshot $snapshot -Root $first
        $snapshot | Add-Member -NotePropertyName approval -NotePropertyValue 'fixture-secret'
        { & $save -Snapshot $snapshot -Root $second } | Should -Throw
        Set-Content "$second/broken.json" '{"approval":"fixture-secret"}'
        $view=Read-Advice -File $sent.File
        $view.gaps | Should -Contain 'HandoffIncomplete'
        $view.release.ruStore | Should -BeExactly Unknown
        $view.coordination.candidates.Count | Should -Be 0
    }
    It 'keeps offline, interrupted API and incomplete pagination unverified' {
        (Read-Advice -Offline).gaps | Should -Contain 'Offline'
        $global:offlineHarness.disconnected=$true
        (Read-Advice).complete | Should -BeFalse
        $global:offlineHarness.disconnected=$false
        $global:offlineHarness.truncated=$true
        (Read-Advice).coordination.candidates.Count | Should -Be 0
        $global:offlineHarness.boards | Should -Be 0
    }
    It 'stops Project calls after denial but retains native children' {
        $global:offlineHarness.denied=$true
        $view=Read-Advice -Number 640
        $view.gaps | Should -Contain 'ProjectAccessError'
        $view.coordination.children -join ',' | Should -BeExactly '641'
        $global:offlineHarness.boards | Should -Be 1
        $view.coordination.candidates.Count | Should -Be 0
    }
}
