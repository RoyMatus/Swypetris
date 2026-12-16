BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../harness/TaskSummary.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '../harness/HandoffStore.psm1') -Force
    function Resolve-HandoffLineage($Records) {
        & (Get-Module HandoffStore) { param($items) Resolve-HandoffLineage -Records $items } $Records
    }
    function New-LineageRecord {
        param([int]$Issue, [string]$Worker='worker-1', [string]$Id,
            [string[]]$Predecessors=@(), [string]$Digest=('a' * 64), [string]$Observed='2026-12-16T10:00:00Z')
        $snapshot = New-TaskSummary -Issue $Issue -WorkerId $Worker -PredecessorIds $Predecessors
        $snapshot.snapshotId = $Id
        $snapshot.observedUtc = $Observed
        [pscustomobject]@{ Digest=$Digest; Snapshot=$snapshot }
    }
    $script:idA='00000000-0000-4000-8000-000000000001'
    $script:idB='00000000-0000-4000-8000-000000000002'
    $script:idC='00000000-0000-4000-8000-000000000003'
    $script:idD='00000000-0000-4000-8000-000000000004'
    $script:idE='00000000-0000-4000-8000-000000000005'
}

Describe 'Resolve-HandoffLineage' {
    It 'returns empty arrays for empty input and a single head for one record' {
        $empty = Resolve-HandoffLineage -Records @()
        @($empty.Heads).Count | Should -Be 0
        @($empty.Records).Count | Should -Be 0
        @($empty.Findings).Count | Should -Be 0

        $record = New-LineageRecord -Issue 41 -Id $script:idA
        $result = Resolve-HandoffLineage -Records @($record)
        @($result.Heads.Snapshot.snapshotId) | Should -Be @($script:idA)
        @($result.Records.Snapshot.snapshotId) | Should -Be @($script:idA)
    }

    It 'preserves both sibling heads independent of input order instead of last-writer-wins' {
        $earlierClock = New-LineageRecord -Issue 41 -Worker 'worker-1' -Id $script:idA -Observed '2026-12-16T09:00:00Z'
        $laterClock = New-LineageRecord -Issue 41 -Worker 'worker-1' -Id $script:idB -Digest ('b' * 64) -Observed '2026-12-16T11:00:00Z'
        $first = Resolve-HandoffLineage -Records @($earlierClock, $laterClock)
        $reversed = Resolve-HandoffLineage -Records @($laterClock, $earlierClock)
        # A synthetic ordinary last-writer fallback would choose only one sibling.
        $lastWriterFallback = @($earlierClock, $laterClock)[-1]
        @($lastWriterFallback).Count | Should -Be 1
        @($first.Heads.Snapshot.snapshotId) | Should -Be @($script:idA, $script:idB)
        @($reversed.Heads.Snapshot.snapshotId) | Should -Be @($script:idA, $script:idB)
        @($first.Records.Snapshot.snapshotId) | Should -Be @($script:idA, $script:idB)
        @($first.Findings) | Should -Contain 'SiblingHeads'
        $first.Findings | Should -Be $reversed.Findings
    }

    It 'resolves siblings only when a later record explicitly names both predecessor heads' {
        $a = New-LineageRecord -Issue 41 -Id $script:idA -Observed '2026-12-16T11:00:00Z'
        $b = New-LineageRecord -Issue 41 -Id $script:idB -Digest ('b' * 64) -Observed '2026-12-16T09:00:00Z'
        $resolution = New-LineageRecord -Issue 41 -Id $script:idC -Digest ('c' * 64) `
            -Predecessors @($script:idA, $script:idB) -Observed '2026-12-16T10:00:00Z'
        $result = Resolve-HandoffLineage -Records @($resolution, $b, $a)
        @($result.Heads.Snapshot.snapshotId) | Should -Be @($script:idC)
        @($result.Records.Snapshot.snapshotId) | Should -Be @($script:idA, $script:idB, $script:idC)
        @($result.Findings) | Should -Not -Contain 'SiblingHeads'
    }

    It 'keeps the safe prior head and quarantines missing-predecessor descendants' {
        $safe = New-LineageRecord -Issue 41 -Id $script:idA
        $missing = New-LineageRecord -Issue 41 -Id $script:idB -Digest ('b' * 64) `
            -Predecessors @($script:idE)
        $descendant = New-LineageRecord -Issue 41 -Id $script:idC -Digest ('c' * 64) `
            -Predecessors @($script:idB)
        $result = Resolve-HandoffLineage -Records @($descendant, $missing, $safe)
        @($result.Heads.Snapshot.snapshotId) | Should -Be @($script:idA)
        @($result.Records.Snapshot.snapshotId) | Should -Be @($script:idA)
        @($result.Findings) | Should -Contain 'MissingPredecessor'
        @($result.Findings) | Should -Contain 'InvalidPredecessor'
    }

    It 'keeps a safe previous record when a later digest is corrupt' {
        $safe = New-LineageRecord -Issue 41 -Id $script:idA
        $corrupt = New-LineageRecord -Issue 41 -Id $script:idB -Digest ('B' * 64) `
            -Predecessors @($script:idA)
        $descendant = New-LineageRecord -Issue 41 -Id $script:idC -Digest ('c' * 64) `
            -Predecessors @($script:idB)
        $result = Resolve-HandoffLineage -Records @($descendant, $corrupt, $safe)
        @($result.Heads.Snapshot.snapshotId) | Should -Be @($script:idA)
        @($result.Records.Snapshot.snapshotId) | Should -Be @($script:idA)
        @($result.Findings) | Should -Contain 'InvalidRecord'
        @($result.Findings) | Should -Contain 'InvalidPredecessor'
    }

    It 'rejects predecessor edges crossing issue or worker boundaries' {
        $a = New-LineageRecord -Issue 41 -Worker 'worker-1' -Id $script:idA
        $otherIssue = New-LineageRecord -Issue 42 -Worker 'worker-1' -Id $script:idB -Digest ('b' * 64) `
            -Predecessors @($script:idA)
        $otherWorker = New-LineageRecord -Issue 41 -Worker 'worker-2' -Id $script:idC -Digest ('c' * 64) `
            -Predecessors @($script:idA)
        $result = Resolve-HandoffLineage -Records @($otherIssue, $otherWorker, $a)
        @($result.Findings) | Should -Contain 'InvalidPredecessor'
        @($result.Heads.Snapshot.snapshotId) | Should -Be @($script:idA)
    }

    It 'detects cycles and removes cycle descendants while retaining unrelated lineages' {
        $a = New-LineageRecord -Issue 41 -Id $script:idA -Predecessors @($script:idB)
        $b = New-LineageRecord -Issue 41 -Id $script:idB -Digest ('b' * 64) -Predecessors @($script:idA)
        $child = New-LineageRecord -Issue 41 -Id $script:idC -Digest ('c' * 64) -Predecessors @($script:idA)
        $independent = New-LineageRecord -Issue 52 -Worker 'worker-2' -Id $script:idD -Digest ('d' * 64)
        $result = Resolve-HandoffLineage -Records @($child, $b, $independent, $a)
        @($result.Findings) | Should -Contain 'Cycle'
        @($result.Records.Snapshot.snapshotId) | Should -Be @($script:idD)
        @($result.Heads.Snapshot.snapshotId) | Should -Be @($script:idD)
    }

    It 'reports ID collisions across writers and quarantines references to the ambiguous ID' {
        $first = New-LineageRecord -Issue 41 -Worker 'worker-1' -Id $script:idA -Digest ('a' * 64)
        $collision = New-LineageRecord -Issue 42 -Worker 'worker-2' -Id $script:idA -Digest ('f' * 64)
        $child = New-LineageRecord -Issue 41 -Worker 'worker-1' -Id $script:idB -Digest ('b' * 64) `
            -Predecessors @($script:idA)
        $result = Resolve-HandoffLineage -Records @($child, $collision, $first)
        @($result.Findings) | Should -Contain 'IdCollision'
        @($result.Findings) | Should -Contain 'InvalidPredecessor'
        @($result.Records).Count | Should -Be 0
        @($result.Heads).Count | Should -Be 0
    }

    It 'deduplicates byte-identical copies and returns findings as sorted unique codes' {
        $a = New-LineageRecord -Issue 41 -Id $script:idA
        $b = New-LineageRecord -Issue 41 -Id $script:idB -Digest ('b' * 64) -Predecessors @($script:idA)
        $missing = New-LineageRecord -Issue 52 -Worker 'worker-2' -Id $script:idC -Digest ('c' * 64) -Predecessors @($script:idE)
        $result = Resolve-HandoffLineage -Records @($b, $a, $a, $missing)
        @($result.Records.Snapshot.snapshotId) | Should -Be @($script:idA, $script:idB)
        $result.Findings | Should -Be @($result.Findings | Sort-Object -Unique)
        @($result.Findings | Select-Object -Unique).Count | Should -Be $result.Findings.Count
    }

    It 'does not mutate snapshots or the records collection' {
        $a = New-LineageRecord -Issue 41 -Id $script:idA
        $b = New-LineageRecord -Issue 41 -Id $script:idB -Digest ('b' * 64) -Predecessors @($script:idA)
        $records = @($b, $a)
        $before = ConvertTo-Json -InputObject $records -Depth 8 -Compress
        $null = Resolve-HandoffLineage -Records $records
        (ConvertTo-Json -InputObject $records -Depth 8 -Compress) | Should -BeExactly $before
    }
}
