BeforeAll {
    $fixture = Join-Path $TestDrive 'issue-writes'
    $harness = New-Item -ItemType Directory -Path "$fixture/harness" -Force
    Copy-Item "$PSScriptRoot/../Update-Issue.ps1" $fixture
    Copy-Item "$PSScriptRoot/../harness/*.psm1" $harness
    $update = "$fixture/Update-Issue.ps1"
    @'
function New-GitHubClient($Repository) { @{Repository=$Repository} }
function Invoke-GitHubRestPaged($Client,$Path) {
    switch ($Path) {
        labels { @{name='core'} }
        assignees { @{login='Owner'} }
        'milestones?state=all' { @{number=12;title='Approved'} }
        default { throw "Unexpected list $Path" }
    }
}
function Invoke-GitHubRest($Client,$Method,$Path,$Body) {
    $f=$global:issueWriteFixture
    if ($Method -eq 'Get') {
        if ($Path -like 'git/ref/heads/*') { $f.baseReads++ }
        switch ($Path) {
            'issues/41' { return @{id=91;number=41;node_id='I41';html_url='https://github.com/RoyMatus/Swypetris/issues/41'} }
            'git/ref/heads/main' { return @{object=@{sha=$f.base}} }
            { $_ -match '^git/ref/heads/codex/epic-[1-9]\d*-integration$' } {
                if ($f.missingCustomBase) { throw 'Fixture base ref missing' }
                return @{ref=($_ -replace '^git/ref/heads/','refs/heads/');object=@{sha=$f.customBase}}
            }
            default { throw "Unexpected GET $Path" }
        }
    }
    Start-FixtureWrite $Path
    switch ($Path) {
        'issues/40/sub_issues' {
            if ($Body.sub_issue_id -ne 7050389164) { throw 'Wrong child' }
            $f.row.ParentIssue=40; $f.other.Children=@(41)
        }
        'issues/41/dependencies/blocked_by' {
            if ($Body.issue_id -ne 7050387947) { throw 'Wrong dependency' }
            $f.row.BlockedBy=@(40); $f.other.Blocking=@(41)
        }
        'issues/41/comments' { $f.row.Comments+=@{Body=$Body.body;Author='RoyMatus'} }
        'issues/41/labels' { $f.row.Labels+=$Body.labels }
        'issues/41/assignees' { $f.row.Assignees+=$Body.assignees }
        'issues/41' {
            if ($Body.labels -or $Body.assignees) { throw 'Replacement is unsafe' }
            if ($Body.state) { $f.row.State=$Body.state; $f.row.StateReason=$Body.state_reason }
            if ($Body.milestone) { $f.row.MilestoneNumber=$Body.milestone }
        }
        default { throw "Unexpected write $Path" }
    }
    if ($f.after -eq $f.calls.Count) { throw 'Response lost' }
}
function Start-FixtureWrite($kind) {
    $f=$global:issueWriteFixture
    $f.calls+=@($kind)
    if ($f.denied) { throw 'INSUFFICIENT_SCOPES' }
    if ($f.before -eq $f.calls.Count) { throw 'Interrupted' }
}
function Invoke-GitHubGraphQL($Client,$Query,$Variables) {
    $f=$global:issueWriteFixture
    if ($Query -match 'query.*ref\(') { return @{repository=@{ref=$null;nameWithOwner='RoyMatus/Swypetris'}} }
    if ($Query -match 'createLinkedBranch') {
        Start-FixtureWrite Branch
        $f.row.LinkedBranches+=@($Variables.name)
        $f.row.BranchRecords+=@{ref=@{name=$Variables.name;target=@{oid=$Variables.oid}}}
    } elseif ($Query -match 'updateProjectV2ItemFieldValue') {
        Start-FixtureWrite $Variables.field
        if ($Variables.field -eq 'S') { $f.row.ProjectStatus=$Variables.option }
        elseif ($Variables.field -eq 'P') { $f.row.ProjectPriority=$Variables.option }
        else { throw 'Wrong field' }
    } else { throw 'Unexpected query' }
    if ($f.after -eq $f.calls.Count) { throw 'Response lost' }
}
Export-ModuleMember -Function New-GitHubClient,Invoke-GitHubRest,Invoke-GitHubRestPaged,Invoke-GitHubGraphQL
'@ | Set-Content "$fixture/GitHub-Api.psm1"
    @'
function Get-IssueGraph($Client,$IssueNumbers,[switch]$IncludeContent,[switch]$SkipProject) {
    $f=$global:issueWriteFixture
    $f.reads++
    if ($f.reads -eq 2) {
        if ($f.advance) { $f.base='c'*40 }
        if ($f.advanceCustom) { $f.customBase='c'*40 }
        if ($f.external) { $f.row.Labels+=@('external') }
        if ($f.move) { $f.row.ProjectItemId='replacement' }
    }
    if (($IssueNumbers -join ',') -eq '40,41') {
        return @{Issues=@($f.other,$f.row);Relations=@{Findings=@();OutsideScope=@()};Complete=$true}
    }
    if ($IssueNumbers.Count -eq 1 -and $IssueNumbers[0] -eq 354) {
        return @{Issues=@($f.parent);Relations=@{Findings=@();OutsideScope=@()};Complete=$true}
    }
    if ($IssueNumbers.Count -ne 1 -or $IssueNumbers[0] -ne 41) { throw 'Wrong scope' }
    @{Issues=@($f.row);Relations=@{Findings=@();OutsideScope=@()};Complete=$true}
}
'@ | Set-Content "$harness/IssueGraph.psm1"
    $url='https://github.com/RoyMatus/Swypetris/pull/42'
}
AfterAll {
    $prefix = [IO.Path]::GetFullPath($fixture) + [IO.Path]::DirectorySeparatorChar
    Get-Module -All | Where-Object { $_.Path -and $_.Path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) } | Remove-Module -Force
    Remove-Variable issueWriteFixture -Scope Global -ErrorAction SilentlyContinue
}
Describe 'Targeted issue updates through the offline API' {
    BeforeEach {
        $pr=@{id='PR42';number=42;url=$url;state='MERGED';merged=$true;mergedAt='2026-01-01'
            baseRefName='main';mergeCommit=@{oid='a'*40};headRefOid='b'*40;repository=@{nameWithOwner='RoyMatus/Swypetris'}}
        $row=@{Repository='RoyMatus/Swypetris';Number=41;NodeId='I41';DatabaseId=91;Complete=$true
            ParentIssue=$null
            State='open';Children=@();Labels=@('original');Assignees=@();Comments=@();LinkedBranches=@();BranchRecords=@()
            ProjectStatus='In Progress';ProjectPriority='Low';ProjectItemId='card';ProjectArchived=$false
            Project=@{id='PVT_kwHOAPYCks4Bk5rX';number=7};ClosingPullRequests=@($pr)
            Fields=@(@{id='S';name='Status';options=@('In Progress','Testing','Backlog','Done' | ForEach-Object {@{id=$_;name=$_}})}
                     @{id='P';name='Priority';options=@(@{id='High';name='High'})})}
        $parent=@{Repository='RoyMatus/Swypetris';Number=354;NodeId='I354';Complete=$true;ReadError=$null
            BranchRecords=@(@{ref=@{name='codex/epic-354-integration';target=@{oid='a'*40}}})}
        $global:issueWriteFixture=$f=@{calls=@();row=$row;parent=$parent;reads=0;baseReads=0;base='a'*40;customBase='a'*40}
    }
    It 'G1 validates malformed completion URLs before any PATCH' {
        { & $update -IssueNumber 41 -State closed -PullRequestUrl bad } | Should -Throw
        $f.calls.Count | Should -Be 0
    }
    It 'combines links with metadata, preserving 64-bit REST IDs through interrupted step <_>' -ForEach (1..2) {
        $row.DatabaseId=7050389164; $row.Issue='RoyMatus/Swypetris#41'
        $f.other=@{Number=40;Issue='RoyMatus/Swypetris#40';Repository=$row.Repository;NodeId='I40';DatabaseId=7050387947;Complete=$true}
        $f.after=$_
        $request=@{IssueNumber=41;ParentIssueNumber=40;BlockedByIssueNumbers=@(40,40);Priority='High'}
        1..2 | ForEach-Object { & $update @request }
        $f.calls | Should -Be @('issues/40/sub_issues','issues/41/dependencies/blocked_by','P')
    }
    It 'does not start a held issue' {
        $row.ProjectStatus='On Hold'
        { & $update -IssueNumber 41 -CreateLinkedBranch codex/held } | Should -Throw '*On Hold*'
        $f.calls.Count | Should -Be 0
    }
    It 'G2 refuses a foreign PR before any write' {
        { & $update -IssueNumber 41 -State closed -PullRequestUrl 'https://github.com/Other/Swypetris/pull/42' } | Should -Throw
        $f.calls.Count | Should -Be 0
    }
    It 'G3 adds only the missing completion comment after auto-close and deduplicates replay' {
        $row.State='closed'; $row.StateReason='completed'
        1..2 | ForEach-Object { & $update -IssueNumber 41 -State closed -Comment Delivered -PullRequestUrl $url }
        $f.calls | Should -Be @('issues/41/comments')
    }
    It 'G4 rejects Inspect with mutation arguments' {
        { & $update -IssueNumber 41 -Inspect -Comment example } | Should -Throw '*Inspect*'
        $f.calls.Count | Should -Be 0
    }
    It 'rejects <_> before unrelated work' -ForEach @('unmerged','base','foreign','missing','cancelled','hash','archived','hold','field','self','milestone','label','state','wrong URL') {
        $params=@{IssueNumber=41;Comment='Final';PullRequestUrl=$url;Priority='High'}
        switch ($_) {
            unmerged { $pr.merged=$false }
            base { $pr.baseRefName='topic' }
            foreign { $pr.repository.nameWithOwner='owner/fork' }
            missing { $row.ClosingPullRequests=@() }
            cancelled { $row.State='closed';$row.StateReason='not_planned' }
            hash { $pr.mergeCommit.oid='' }
            archived { $row.ProjectArchived=$true }
            hold { $row.ProjectStatus='On Hold';$params.Status='Testing' }
            field { $params.Status='Testing';$params.Priority='bogus' }
            self { $params.ParentIssueNumber=41 }
            milestone { $params.MilestoneTitle='Invented' }
            label { $params.AddLabels='Invented' }
            state { $params.Status='Done' }
            'wrong URL' { $params.PullRequestUrl=$url+'0' }
        }
        { & $update @params } | Should -Throw
        $f.calls.Count | Should -Be 0
    }
    It 'limits the preview to a validated diff' {
        & $update -IssueNumber 41 -Priority High -Comment Test -WhatIf
        $f.calls.Count | Should -Be 0
        $f.reads | Should -BeGreaterThan 0
    }
    It 'uses additive metadata and retains a concurrent label' {
        $f.external=$true
        $params=@{IssueNumber=41;AddLabels=@('core','core');AddAssignees='Owner';MilestoneTitle='Approved'}
        1..2 | ForEach-Object { & $update @params }
        $row.Labels | Should -Be @('original','external','core')
        $row.Assignees | Should -Be @('Owner')
        $row.MilestoneNumber | Should -Be 12
        $f.calls.Count | Should -Be 3
    }
    It 'stops on a replaced item' {
        $f.move=$true
        { & $update -IssueNumber 41 -Status Testing } | Should -Throw
        $f.calls.Count | Should -Be 0
    }
    It 'stops Project requests at permission loss' {
        $f.denied=$true
        { & $update -IssueNumber 41 -Priority High -Status Testing } | Should -Throw '*ProjectAccessError*'
        $f.calls.Count | Should -Be 1
        $f.reads | Should -Be 2
    }
    It 'checks main again before creating a linked branch' {
        $f.advance=$true
        { & $update -IssueNumber 41 -CreateLinkedBranch codex/fixture } | Should -Throw '*changed*'
        $f.calls.Count | Should -Be 0
    }
    It 'reconciles an uncertain branch create against its linked ref' {
        $f.after=1
        1..2 | ForEach-Object { & $update -IssueNumber 41 -CreateLinkedBranch codex/fixture }
        $f.calls | Should -Be @('Branch')
    }
    It 'creates a reserved epic integration child from its expected native parent base and replays idempotently' {
        $row.ParentIssue=354
        $f.parent.BranchRecords=@(@{ref=@{name='codex/epic-354-integration';target=@{oid='a'*40}}})
        $request=@{IssueNumber=41;CreateLinkedBranch='codex/issue-41-work'
            BranchBase='codex/epic-354-integration';ExpectedBaseSha=('a'*40)}
        1..2 | ForEach-Object { & $update @request }
        $f.calls | Should -Be @('Branch')
        $row.BranchRecords[0].ref.target.oid | Should -Be ('a'*40)
    }
    It 'rejects custom branch base arguments outside branch creation and on Inspect' {
        { & $update -IssueNumber 41 -BranchBase 'codex/epic-354-integration' -ExpectedBaseSha ('a'*40) } | Should -Throw '*CreateLinkedBranch*'
        { & $update -IssueNumber 41 -CreateLinkedBranch codex/child -BranchBase 'codex/epic-354-integration' } | Should -Throw '*ExpectedBaseSha*'
        { & $update -IssueNumber 41 -CreateLinkedBranch codex/child -ExpectedBaseSha ('a'*40) } | Should -Throw '*BranchBase*'
        { & $update -IssueNumber 41 -Inspect -CreateLinkedBranch codex/child -BranchBase 'codex/epic-354-integration' -ExpectedBaseSha ('a'*40) } | Should -Throw '*Inspect*'
        $f.calls.Count | Should -Be 0
    }
    It 'restricts the custom ref and its native parent, excluding epic 345' {
        $row.ParentIssue=354
        { & $update -IssueNumber 41 -CreateLinkedBranch codex/child -BranchBase 'codex/main' -ExpectedBaseSha ('a'*40) } | Should -Throw '*BranchBase*'
        { & $update -IssueNumber 41 -CreateLinkedBranch codex/child -BranchBase 'codex/epic-345-integration' -ExpectedBaseSha ('a'*40) } | Should -Throw '*345*'
        $f.parent.BranchRecords=@()
        { & $update -IssueNumber 41 -CreateLinkedBranch codex/child -BranchBase 'codex/epic-354-integration' -ExpectedBaseSha ('a'*40) } | Should -Throw '*native parent linked branch*'
        $f.reads=0
        $row.ParentIssue=$null
        { & $update -IssueNumber 41 -CreateLinkedBranch codex/child -BranchBase 'codex/epic-354-integration' -ExpectedBaseSha ('a'*40) } | Should -Throw '*parent*'
        $f.baseReads | Should -Be 0
        $f.calls.Count | Should -Be 0
    }
    It 'fails before mutation on stale, moved, or missing custom base refs' {
        $row.ParentIssue=354
        $f.parent.BranchRecords=@(@{ref=@{name='codex/epic-354-integration';target=@{oid='b'*40}}})
        { & $update -IssueNumber 41 -CreateLinkedBranch codex/child -BranchBase 'codex/epic-354-integration' -ExpectedBaseSha ('b'*40) } | Should -Throw '*stale*'
        $f.calls.Count | Should -Be 0
        $f.parent.BranchRecords=@(@{ref=@{name='codex/epic-354-integration';target=@{oid='a'*40}}})
        $f.reads=0; $f.advanceCustom=$true
        { & $update -IssueNumber 41 -CreateLinkedBranch codex/child -BranchBase 'codex/epic-354-integration' -ExpectedBaseSha ('a'*40) } | Should -Throw '*stale or moved*'
        $f.calls.Count | Should -Be 0
        $f.advanceCustom=$false; $f.reads=0; $f.missingCustomBase=$true
        { & $update -IssueNumber 41 -CreateLinkedBranch codex/child -BranchBase 'codex/epic-354-integration' -ExpectedBaseSha ('a'*40) } | Should -Throw '*missing*'
        $f.calls.Count | Should -Be 0
    }
    It 'recovers from a lost acknowledgement at step <_> without a duplicate' -ForEach (1..7) {
        $f.after=$_
        $params=@{IssueNumber=41;Comment='Delivered';PullRequestUrl=$url;State='closed';Priority='High'
            Status='Done';AddLabels='core';AddAssignees='Owner';MilestoneNumber=12}
        & $update @params
        & $update @params
        $f.calls.Count | Should -Be 7
        $row.Comments.Count | Should -Be 1
        $row.StateReason | Should -Be 'completed'
        $row.ProjectStatus | Should -Be Done
    }
    It 'stops before step <_> and resumes only outstanding mutations' -ForEach (1..7) {
        $f.before=$_
        $params=@{IssueNumber=41;Comment='Delivered';PullRequestUrl=$url;State='closed';Priority='High'
            Status='Done';AddLabels='core';AddAssignees='Owner';MilestoneNumber=12}
        { & $update @params } | Should -Throw '*unconfirmed*'
        $f.calls.Count | Should -Be $_
        & $update @params
        $f.calls.Count | Should -Be 8
        $row.Comments.Count | Should -Be 1
        $row.ProjectStatus | Should -Be Done
    }
    It 'keeps one completion identity across edited drafts' {
        & $update -IssueNumber 41 -Comment Delivered -PullRequestUrl $url -State closed
        { & $update -IssueNumber 41 -Comment Revised -PullRequestUrl $url } | Should -Throw '*conflict*'
        $row.Comments.Count | Should -Be 1
    }
    It 'rejects a foreign PR while preparing a local draft' {
        { & "$PSScriptRoot/../release/New-TicketCompletion.ps1" -Issue 41 -Behavior Test -PullRequestUrl 'https://github.com/x/y/pull/42' -OutputDirectory "$TestDrive/foreign" } | Should -Throw '*PullRequestUrl*'
        Test-Path "$TestDrive/foreign" | Should -BeFalse
    }
}
