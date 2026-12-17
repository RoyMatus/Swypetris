BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../harness/TaskGuidance.psm1') -Force
    function New-GuidanceIssue([int]$Number,$Parent=$null) {
        @{
            Number=$Number;Repository='RoyMatus/Swypetris';State='open';Children=@();ParentIssue=$Parent
            BlockedBy=@();Blocking=@();LinkedBranches=@();BranchRecords=@();ClosingPullRequests=@()
            ProjectStatus='Backlog';ProjectArchived=$false;Complete=$true;CommentCount=0;Comments=@()
            Body="**Owned scope** — tools/test-$Number.ps1, tools/tests/Case$Number.Tests.ps1."
        }
    }
    function Set-DeliveredFixture($Issue) {
        $Issue.State='closed'; $Issue.StateReason='completed'; $Issue.ProjectStatus='Done'
        $Issue.ClosingPullRequests=@(@{
            number=101;url='https://github.com/RoyMatus/Swypetris/pull/101';state='MERGED';merged=$true
            mergeCommit=@{oid='a' * 40};headRefOid='b' * 40;baseRefName='main'
            repository=@{nameWithOwner='RoyMatus/Swypetris'}
        })
        $Issue.Comments=@(@{Body="Verified.`n`nPR: https://github.com/RoyMatus/Swypetris/pull/101"})
        $Issue.CommentCount=1
    }
    function Get-FixtureAdvice {
        Get-TaskCoordination -Number $target -Graph $graph -Handoff $handoff -Git $git -ObservedUtc $now
    }
}
Describe 'Read-only issue coordination' {
    BeforeEach {
        $target=99
        $now=[datetimeoffset]'2026-03-01T10:00:00Z'
        $root=New-GuidanceIssue 99
        $root.Children=@(12,11)
        $first=New-GuidanceIssue 12 99
        $second=New-GuidanceIssue 11 99
        $graph=@{
            Schema=1;Complete=$true;Repository='RoyMatus/Swypetris';CapturedUtc=$now.ToString('o')
            Issues=@($second,$root,$first);Relations=@{Complete=$true;Findings=@()}
        }
        $git=@{Head='b' * 40;Main='a' * 40;Base='a' * 40;Branch='codex/12-test';Dirty=$false
            KnownCommits=@(('a' * 40),('b' * 40));MainCommits=@(('a' * 40));Mode='Integrated';ChangedPaths=@('tools/test-12.ps1')}
        $handoff=$null
    }
    It 'orders by native children and offers independent scopes only under the verified integration policy' {
        $advice=Get-FixtureAdvice
        $advice.complete | Should -BeTrue
        ($advice.tasks.number -join ',') | Should -Be '99,12,11'
        ($advice.candidates -join ',') | Should -Be '12,11'
        $advice.tasks[1].ownedFiles | Should -Contain 'tools/test-12.ps1'
        $git.Mode='Sequential'
        ((Get-FixtureAdvice).candidates -join ',') | Should -Be '12'
        $target=345; $root.Number=345; $first.ParentIssue=345; $second.ParentIssue=345
        $git.Mode='Integrated'
        (Get-FixtureAdvice).candidates.Count | Should -Be 0
    }
    It 'keeps technical blockers distinct from queue order' {
        $second.BlockedBy=@(12); $first.Blocking=@(11)
        $r=Get-FixtureAdvice
        $r.tasks[2].blockers | Should -Contain 12
        $r.candidates | Should -Not -Contain 11
        Set-DeliveredFixture $first
        $r=Get-FixtureAdvice
        $r.tasks[1].state | Should -Be 'Delivered'
        $r.tasks[2].blockers.Count | Should -Be 0
        $r.candidates | Should -Contain 11
    }
    It 'never relies on closed state or a non-main PR alone' {
        Set-DeliveredFixture $first
        $first.ClosingPullRequests[0].baseRefName='feature'
        (Get-FixtureAdvice).tasks[1].gaps | Should -Contain 'MissingMainMerge'
        $first.ClosingPullRequests=@()
        (Get-FixtureAdvice).tasks[1].state | Should -Not -Be 'Delivered'
    }
    It 'distinguishes a missing completion from duplicates and a missing merge commit' {
        Set-DeliveredFixture $first
        $first.Comments[0].Body = 'PR: https://github.com/RoyMatus/Swypetris/pull/1010'
        (Get-FixtureAdvice).tasks[1].gaps | Should -Contain 'MissingCompletion'
        Set-DeliveredFixture $first
        $first.Comments += $first.Comments[0]; $first.CommentCount=2
        (Get-FixtureAdvice).conflicts | Should -Contain 'DuplicateCompletion'
        Set-DeliveredFixture $first
        $git.KnownCommits=@($git.Head)
        (Get-FixtureAdvice).tasks[1].gaps | Should -Contain 'MissingCommit'
    }
    It 'respects holds, cancellations and active testing even on a standalone issue' {
        $root.Children=@(); $graph.Issues=@($root)
        $root.ProjectStatus='On Hold'
        (Get-FixtureAdvice).state | Should -Be 'OnHold'
        (Get-FixtureAdvice).candidates.Count | Should -Be 0
        $root.ProjectStatus='Testing'
        (Get-FixtureAdvice).state | Should -Be 'Testing'
        $root.State='closed';$root.StateReason='not_planned'
        (Get-FixtureAdvice).state | Should -Be 'Cancelled'
    }
    It 'reports partial graphs, cycles and inaccessible Project without guessing' {
        $graph.ProjectAccessError='private detail'; $graph.Complete=$false
        $r=Get-FixtureAdvice
        $r.gaps | Should -Contain 'ProjectAccessError'
        $r.candidates.Count | Should -Be 0
        ($r | ConvertTo-Json -Depth 10) | Should -Not -Match 'private detail'
        $graph.Remove('ProjectAccessError')
        $graph.Relations.Findings=@(@{Code='DEPENDENCY_CYCLE'})
        (Get-FixtureAdvice).conflicts | Should -Contain 'DEPENDENCY_CYCLE'
        $graph.Issues=@($root,$first)
        (Get-FixtureAdvice).tasks[2].state | Should -Be 'Unknown'
    }
    It 'provides portable ownership offline but never treats advisory integration as delivery' {
        $graph=$null
        $handoff=@{Heads=@(@{Snapshot=@{issue=99;advisoryOnly=$true;ownership=@('tools/foo.ps1')
            integrated=$git.Head;base=$git.Base;observedUtc=$now.ToString('o')}})}
        $r=Get-FixtureAdvice
        $r.state | Should -Be 'Unknown'
        $r.tasks[0].ownedFiles | Should -Contain 'tools/foo.ps1'
        $r.next | Should -Be 'InspectGitHub'
        $r.complete | Should -BeFalse
    }
    It 'marks overdue snapshots and changed bases separately without executing suggestions' {
        $handoff=@{Heads=@(@{Snapshot=@{issue=12;advisoryOnly=$true;ownership=@('tools/foo.ps1')
            nextStep='$(throw "bad-action")';base='c' * 40;observedUtc=$now.AddHours(-25).ToString('o')}})}
        $r=Get-FixtureAdvice
        $r.tasks[1].gaps | Should -Contain 'StaleHandoff'
        $r.tasks[1].gaps | Should -Contain 'ChangedBase'
        $r.complete | Should -BeFalse
        $r.candidates.Count | Should -Be 0
        ($r | ConvertTo-Json -Depth 10) | Should -Not -Match 'bad-action'
    }
    It 'returns stable advice and blocks overlapping scopes and unsafe branch text' {
        $second.Body=$first.Body + ' $(throw "bad-action") C:\secret.txt'
        $second.LinkedBranches=@('$(throw "bad-action")')
        $r=Get-FixtureAdvice
        $r.conflicts | Should -Contain 'OwnershipOverlap'
        $r.candidates.Count | Should -Be 0
        $json=$r | ConvertTo-Json -Depth 10 -Compress
        $json | Should -Not -Match 'bad-action|secret'
        (Get-FixtureAdvice | ConvertTo-Json -Depth 10 -Compress) | Should -BeExactly $json
    }
    It 'removes hints for dirty work, a changed main or unknown integration mode' {
        $git.Dirty=$true
        (Get-FixtureAdvice).candidates.Count | Should -Be 0
        $git.Dirty=$false; $git.Base='c' * 40
        (Get-FixtureAdvice).gaps | Should -Contain 'ChangedBase'
        $git.Mode='Unknown'
        (Get-FixtureAdvice).complete | Should -BeFalse
    }
    It 'honors earlier siblings without inventing a dependency for a standalone child query' {
        $target=11; $git.Mode='Sequential'
        $r=Get-FixtureAdvice
        $r.candidates.Count | Should -Be 0
        $r.tasks[0].blockers.Count | Should -Be 0
        $r.next | Should -BeExactly 'ReviewQueue'
        Set-DeliveredFixture $first
        (Get-FixtureAdvice).candidates | Should -Contain 11
        $root.ProjectStatus='On Hold'
        (Get-FixtureAdvice).candidates.Count | Should -Be 0
    }
    It 'withholds parallel candidates when workers claim the same file or a pending scope is missing' {
        $second.Body=''
        (Get-FixtureAdvice).candidates.Count | Should -Be 0
        $handoff=@{Heads=@(foreach ($worker in 'worker-1','worker-2') {
            @{Snapshot=@{issue=11;advisoryOnly=$true;ownership=@('tools/common.ps1')
                observedUtc=$now.ToString('o');workerId=$worker}}
        })}
        (Get-FixtureAdvice).conflicts | Should -Contain 'OwnershipOverlap'
    }
    It 'refuses a completion whose merge is unreachable from main, even when the object exists' {
        Set-DeliveredFixture $first
        $git.MainCommits=@()
        $r=Get-FixtureAdvice
        $r.tasks[1].state | Should -Be 'ClosedUnverified'
        $r.gaps | Should -Contain 'MissingMainHistory'
    }
    It 'does not promote a handoff claim or an already open PR into a new work candidate' {
        $handoff=@{Heads=@(@{Snapshot=@{issue=11;advisoryOnly=$true;ownership=@('tools/foo.ps1')
            integrated=$git.Head;observedUtc=$now.ToString('o')}})}
        $first.LinkedBranches=@('codex/12-test')
        $r=Get-FixtureAdvice
        $r.tasks[2].state | Should -Be 'Backlog'
        $r.tasks[1].linkedBranches | Should -Contain 'codex/12-test'
        $r.candidates | Should -Not -Contain 12
    }
}
