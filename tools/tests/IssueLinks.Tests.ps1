BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../harness/IssueLinks.psm1') -Force
    $script:repository = 'RoyMatus/Swypetris'
    function New-IssueRow {
        param([int]$Number, $ParentIssue=$null, [int[]]$Children=@(),
            [int[]]$BlockedBy=@(), [int[]]$Blocking=@(), [int]$DatabaseId=0,
            [string]$Repository='RoyMatus/Swypetris', [string]$NodeId='')
        if (!$DatabaseId) { $DatabaseId = 100000 + $Number }
        if (!$NodeId) { $NodeId = "I_$Number" }
        [pscustomobject]@{
            Issue = "$Repository#$Number"
            Repository = $Repository
            Number = $Number
            NodeId = $NodeId
            DatabaseId = $DatabaseId
            ParentIssue = $ParentIssue
            Children = [int[]]$Children
            BlockedBy = [int[]]$BlockedBy
            Blocking = [int[]]$Blocking
            State = 'open'
            StateReason = $null
        }
    }
}

Describe 'Get-IssueLinkPlan' {
    It 'plans a parent and reciprocal blocked-by/blocking additions with REST IDs' {
        $rows = @(
            (New-IssueRow -Number 1 -DatabaseId 7001),
            (New-IssueRow -Number 2 -DatabaseId 7002),
            (New-IssueRow -Number 3 -DatabaseId 7003)
        )
        $before = ConvertTo-Json -InputObject $rows -Depth 8 -Compress
        $plan = @(Get-IssueLinkPlan -Issues $rows -IssueNumber 1 -Intent @{
            ParentIssueNumber=2; BlockedByIssueNumbers=@(3); BlocksIssueNumbers=@(2)
        })
        $plan.Count | Should -Be 3
        $plan[0].Kind | Should -BeExactly 'Parent'
        $plan[0].Path | Should -BeExactly 'issues/2/sub_issues'
        $plan[0].Body.sub_issue_id | Should -Be 7001
        $plan[1].Kind | Should -BeExactly 'Dependency'
        $plan[1].Path | Should -BeExactly 'issues/1/dependencies/blocked_by'
        $plan[1].Body.issue_id | Should -Be 7003
        $plan[2].Kind | Should -BeExactly 'Dependency'
        $plan[2].Path | Should -BeExactly 'issues/2/dependencies/blocked_by'
        $plan[2].Body.issue_id | Should -Be 7001
        (ConvertTo-Json -InputObject $rows -Depth 8 -Compress) | Should -BeExactly $before
    }

    It 'returns no operations when every requested relation already exists' {
        $rows = @(
            (New-IssueRow -Number 1 -ParentIssue 2 -BlockedBy @(3) -Blocking @(4)),
            (New-IssueRow -Number 2 -Children @(1)),
            (New-IssueRow -Number 3 -Blocking @(1)),
            (New-IssueRow -Number 4 -BlockedBy @(1))
        )
        $plan = @(Get-IssueLinkPlan -Issues $rows -IssueNumber 1 -Intent @{
            ParentIssueNumber=2; BlockedByIssueNumbers=@(3,3); BlocksIssueNumbers=@(4)
        })
        $plan.Count | Should -Be 0
    }

    It 'rejects self-links, invalid numbers, missing issues and repository mismatches' {
        $rows = @((New-IssueRow -Number 1), (New-IssueRow -Number 2))
        { Get-IssueLinkPlan -Issues $rows -IssueNumber 1 -Intent @{ParentIssueNumber=1} } | Should -Throw '*own parent*'
        { Get-IssueLinkPlan -Issues $rows -IssueNumber 1 -Intent @{BlockedByIssueNumbers=@(1)} } | Should -Throw '*block itself*'
        { Get-IssueLinkPlan -Issues $rows -IssueNumber 1 -Intent @{BlocksIssueNumbers=@(0)} } | Should -Throw '*positive*'
        { Get-IssueLinkPlan -Issues $rows -IssueNumber 1 -Intent @{BlockedByIssueNumbers=@(99)} } | Should -Throw '*missing*'
        $foreign = @((New-IssueRow -Number 1), (New-IssueRow -Number 2 -Repository 'Other/Repo'))
        { Get-IssueLinkPlan -Issues $foreign -IssueNumber 1 -Intent @{BlockedByIssueNumbers=@(2)} } | Should -Throw '*foreign*'
    }

    It 'rejects duplicate issue and conflicting node or REST identities' {
        $duplicateNumber = @((New-IssueRow -Number 1), (New-IssueRow -Number 1 -DatabaseId 7002))
        { Get-IssueLinkPlan -Issues $duplicateNumber -IssueNumber 1 -Intent @{} } | Should -Throw '*duplicate issue number*'
        $duplicateNode = @((New-IssueRow -Number 1 -NodeId 'same'), (New-IssueRow -Number 2 -NodeId 'same'))
        { Get-IssueLinkPlan -Issues $duplicateNode -IssueNumber 1 -Intent @{} } | Should -Throw '*node ID conflict*'
        $duplicateDatabaseId = @((New-IssueRow -Number 1 -DatabaseId 5), (New-IssueRow -Number 2 -DatabaseId 5))
        { Get-IssueLinkPlan -Issues $duplicateDatabaseId -IssueNumber 1 -Intent @{} } | Should -Throw '*REST ID conflict*'
    }

    It 'rejects reparenting and an existing graph with non-reciprocal links' {
        $rows = @((New-IssueRow -Number 1 -ParentIssue 2), (New-IssueRow -Number 2 -Children @(1)), (New-IssueRow -Number 3))
        { Get-IssueLinkPlan -Issues $rows -IssueNumber 1 -Intent @{ParentIssueNumber=3} } | Should -Throw '*reparent*'
        $broken = @((New-IssueRow -Number 1 -BlockedBy @(2)), (New-IssueRow -Number 2))
        { Get-IssueLinkPlan -Issues $broken -IssueNumber 1 -Intent @{} } | Should -Throw '*reciprocal*'
    }

    It 'rejects proposed parent and dependency cycles using the shared relation validator' {
        $parentCycle = @((New-IssueRow -Number 1 -Children @(2)), (New-IssueRow -Number 2 -ParentIssue 1))
        { Get-IssueLinkPlan -Issues $parentCycle -IssueNumber 1 -Intent @{ParentIssueNumber=2} } | Should -Throw '*PARENT_CHILD_CYCLE*'
        $dependencyCycle = @(
            (New-IssueRow -Number 1 -BlockedBy @(2)),
            (New-IssueRow -Number 2 -Blocking @(1))
        )
        { Get-IssueLinkPlan -Issues $dependencyCycle -IssueNumber 2 -Intent @{BlockedByIssueNumbers=@(1)} } | Should -Throw '*DEPENDENCY_CYCLE*'
    }

    It 'rejects appending a child when its dependencies contradict child order' {
        $rows = @(
            (New-IssueRow -Number 1 -Children @(2)),
            (New-IssueRow -Number 2 -ParentIssue 1 -BlockedBy @(3)),
            (New-IssueRow -Number 3 -Blocking @(2))
        )
        { Get-IssueLinkPlan -Issues $rows -IssueNumber 3 -Intent @{ParentIssueNumber=1} } |
            Should -Throw '*CHILD_ORDER_CONTRADICTS_DEPENDENCY*'
    }

    It 'requires the target node and validates the incoming graph before planning' {
        $rows = @((New-IssueRow -Number 1))
        { Get-IssueLinkPlan -Issues $rows -IssueNumber 9 -Intent @{} } | Should -Throw '*target issue*'
        $rows = @((New-IssueRow -Number 1 -ParentIssue 77))
        { Get-IssueLinkPlan -Issues $rows -IssueNumber 1 -Intent @{} } | Should -Throw '*complete reciprocal graph*'
    }
}
