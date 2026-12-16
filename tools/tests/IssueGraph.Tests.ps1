BeforeAll {
    $fixture = Join-Path $TestDrive 'read-only'
    $harness = New-Item -ItemType Directory -Path "$fixture/harness" -Force
    Copy-Item "$PSScriptRoot/../Update-Issue.ps1","$PSScriptRoot/../Sync-IssueProject.ps1" $fixture
    if (Test-Path "$PSScriptRoot/../harness/IssueGraph.psm1") {
        Copy-Item "$PSScriptRoot/../harness/IssueGraph.psm1","$PSScriptRoot/../harness/IssueRelations.psm1" $harness
    }
    @'
function New-GitHubClient($Repository) { [pscustomobject]@{Repository=$Repository} }
function Invoke-GitHubRestPaged($Client,$Path) {}
function Invoke-GitHubRest($Client,$Method,$Path) {
    if ($Method -ne 'Get') { $global:readOnlyGraph.writes++; throw 'Unexpected write' }
    $number=[int]($Path.Split('/')[-1])
    @{id=$number;node_id="I$number";number=$number;title='Fixture';state='closed';state_reason='completed';
      html_url="https://github.com/RoyMatus/Swypetris/issues/$number";assignees=@();labels=@()}
}
function Invoke-GitHubGraphQL($Client,$Query,$Variables) {
    $test=$global:readOnlyGraph
    if ($Query -match 'mutation') { $test.writes++; throw 'Unexpected mutation' }
    if ($test.fault) { throw $test.fault }
    $n=$Variables.number
    $repo=@{nameWithOwner='RoyMatus/Swypetris'}
    $issue=@{id="I$n";databaseId=$n;number=$n;repository=$repo;title='Fixture';body='details';updatedAt='2026-01-01T10:00:00Z'
             url="https://github.com/RoyMatus/Swypetris/issues/$n";state='CLOSED';stateReason=$test.reason}
    foreach($field in @('linkedBranches','comments','subIssues','labels','assignees','blocking','blockedBy','timelineItems','closedByPullRequestsReferences')){
        $issue[$field]=@{nodes=@();pageInfo=@{hasNextPage=$false}}
    }
    $issue.projectItems=@{nodes=@(@{id='alien';project=@{number=7;id='foreign'};fieldValues=@{nodes=@(@{field=@{name='Status'};name='Foreign'})}})}
    $issue.comments.nodes=@(@{id='C';body='evidence';url='https://github.com/RoyMatus/Swypetris/issues/170#issuecomment-1';author=@{login='owner'};createdAt='2026-01-01T10:00:00Z'})
    $issue.closedByPullRequestsReferences.nodes=@(@{id='P';number=344;state='MERGED';merged=$true;repository=$repo;url='https://github.com/RoyMatus/Swypetris/pull/344'})
    if ($test.paged) {
        $more=(!$Variables.after -or $test.stall)
        $range=if (!$Variables.after) {1..100} else {@(101)}
        $issue.subIssues=@{nodes=@(foreach($child in $range){@{id="I$child";number=$child;repository=$repo;state='OPEN'}})
                           pageInfo=@{hasNextPage=$more;endCursor='next'}}
        $issue.linkedBranches=@{nodes=@(foreach($child in $range){@{id="L$child";ref=@{name="topic/$child";target=@{oid='a'*40}}}})
                               pageInfo=@{hasNextPage=$more;endCursor='next'}}
    }
    @{repository=@{nameWithOwner=$repo.nameWithOwner;issue=$issue}}
}
Export-ModuleMember -Function *
'@ | Set-Content "$fixture/GitHub-Api.psm1"
    @'
function Get-VerifiedIssueProject($Client,$IssueNumber,$IssueId) {
    $state=$global:readOnlyGraph
    $state.projects++
    if ($state.boardLimit) { throw 'GitHub GraphQL RATE_LIMITED.' }
    if ($state.foreign) { throw 'Foreign project identity.' }
    if ($state.denied) { throw 'ProjectAccessError: permission denied' }
    $project=@{id='PVT_kwHOAPYCks4Bk5rX';number=7;title='Swypetris';url='https://github.com/users/RoyMatus/projects/7'}
    @{Project=$project;Views=@(@{name='Open';filter='is:open'});Fields=@(@{id='s';name='Status';options=@(@{id='testing';name='Testing'})})
      Item=@{id="item$IssueNumber";isArchived=$state.archived;project=$project;fieldValues=@{nodes=@(@{field=@{id='s';name='Status'};name=$state.status})}}}
}
Export-ModuleMember -Function Get-VerifiedIssueProject
'@ | Set-Content "$fixture/harness/ProjectReader.psm1"
}
AfterAll {
    Get-Module -All | Where-Object { $_.Path -and $_.Path.StartsWith($fixture,[StringComparison]::OrdinalIgnoreCase) } | Remove-Module -Force
    Remove-Variable readOnlyGraph -Scope Global -ErrorAction SilentlyContinue
}
Describe 'Read-only issue graph' {
    BeforeEach {
        $global:readOnlyGraph=@{writes=0;projects=0;status='Testing';reason='COMPLETED';archived=$false}
    }
    AfterEach { $global:readOnlyGraph.writes | Should -Be 0 }
    It 'never accepts the only card from a foreign project numbered seven' {
        $global:readOnlyGraph.foreign=$true
        { & "$fixture/Update-Issue.ps1" -IssueNumber 170 -Inspect } | Should -Throw '*Foreign*'
    }
    It 'includes later children and branches and distinguishes closure evidence from status' {
        $global:readOnlyGraph.paged=$true
        $result=& "$fixture/Update-Issue.ps1" -IssueNumber 170 -Inspect -IncludeContent
        $result.Children.Count | Should -Be 101
        $result.LinkedBranches[-1] | Should -Be 'topic/101'
        $result.Comments[0].Body | Should -Be 'evidence'
        $result.ClosingPullRequests[0].number | Should -Be 344
        $result.ProjectStatus | Should -Be 'Testing'
        $result.FieldAvailability.Testing | Should -BeFalse
        $result.StateReason | Should -Be 'completed'
    }
    It 'rejects a stalled issue cursor' {
        $global:readOnlyGraph.paged=$true
        $global:readOnlyGraph.stall=$true
        { & "$fixture/Update-Issue.ps1" -IssueNumber 170 -Inspect } | Should -Throw '*pagination*'
    }
    It 'reports closed fixture 170 without changing an archived card or a view' {
        $global:readOnlyGraph.archived=$true
        $graph=& "$fixture/Sync-IssueProject.ps1" -IssueNumbers 170 -Inspect
        $graph.Issues[0].ProjectArchived | Should -BeTrue
        $graph.Issues[0].Views[0].filter | Should -Be 'is:open'
        $graph.StaleClosedIssues | Should -Be @(170)
        $graph.Issues[0].UpdatedAt | Should -Not -BeNullOrEmpty
        $graph.Complete | Should -BeTrue
    }
    It 'preserves cancelled and explicitly held work' {
        $global:readOnlyGraph.status='On Hold'
        $global:readOnlyGraph.reason='NOT_PLANNED'
        $graph=& "$fixture/Sync-IssueProject.ps1" -IssueNumbers 188 -Inspect
        $graph.StaleClosedIssues.Count | Should -Be 0
        $graph.Issues[0].ProjectStatus | Should -Be 'On Hold'
        $graph.Issues[0].StateReason | Should -Be 'not_planned'
    }
    It 'keeps issue facts but stops all project reads after one access error' {
        $global:readOnlyGraph.denied=$true
        $graph=& "$fixture/Sync-IssueProject.ps1" -IssueNumbers @(170,188) -Inspect
        $graph.ProjectAccessError | Should -Match 'ProjectAccessError'
        $graph.Complete | Should -BeFalse
        $graph.Issues.Number | Should -Be @(170,188)
        $global:readOnlyGraph.projects | Should -Be 1
    }
    It 'keeps independent issue facts after a project rate limit without claiming an access error' {
        $global:readOnlyGraph.boardLimit=$true
        $graph=& "$fixture/Sync-IssueProject.ps1" -IssueNumbers @(170,188) -Inspect
        $graph.Complete | Should -BeFalse
        $graph.ProjectAccessError | Should -BeNullOrEmpty
        $graph.ProjectReadError | Should -Match 'rate'
        $graph.Issues[1].Comments[0].Body | Should -Be 'evidence'
        $global:readOnlyGraph.projects | Should -Be 1
    }
    It 'reports incomplete read-only REST fallback on <fault>' -ForEach @(@{fault='RATE_LIMITED'},@{fault='offline'}) {
        $global:readOnlyGraph.fault=$fault
        $graph=& "$fixture/Sync-IssueProject.ps1" -IssueNumbers 170 -Inspect
        $graph.Complete | Should -BeFalse
        $graph.Issues[0].Number | Should -Be 170
        $graph.Issues[0].ReadError | Should -Not -BeNullOrEmpty
        $global:readOnlyGraph.projects | Should -Be 0
    }
}
