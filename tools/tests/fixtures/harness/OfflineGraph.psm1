# A closed transport boundary. No credentials, native GitHub client or live calls.
function New-GitHubClient($Repository) { [pscustomobject]@{Repository=$Repository} }
function Invoke-GitHubRest($Client,$Method,$Path) {
    $s=$global:offlineHarness
    if ($Method -ne 'Get') { $s.writes++; throw 'Unexpected write' }
    if ($s.disconnected) { throw 'Offline' }
    if ($Path -ceq 'git/ref/heads/main') { return @{object=@{sha=$s.main}} }
    throw 'Unexpected read'
}
function Invoke-GitHubGraphQL($Client,$Query,$Variables) {
    $s=$global:offlineHarness
    if ($Query -match 'mutation') { $s.writes++; throw 'Unexpected mutation' }
    if ($s.disconnected) { throw 'Offline' }
    $repo=@{nameWithOwner='RoyMatus/Swypetris'}
    $n=$Variables.number
    $row=@{id="I$n";databaseId=$n;number=$n;repository=$repo;title='Fixture';state='OPEN'
        url="https://github.com/RoyMatus/Swypetris/issues/$n";updatedAt='2026-03-01T10:00:00Z'
        body='**Owned scope** — tools/reader.ps1. $(throw "Do not execute")'}
    if ($Query -match 'projectV2\(') {
        $s.boards++
        if ($s.denied) { throw 'INSUFFICIENT_SCOPES' }
        $board=@{
            id='PVT_kwHOAPYCks4Bk5rX';number=7;title='Board';url='https://github.com/users/RoyMatus/projects/7'
            fields=@{nodes=@(@{id='S';name='Status';dataType='SINGLE_SELECT';options=@(@{id='B';name='Backlog'})});pageInfo=@{hasNextPage=$false}}
            views=@{nodes=@();pageInfo=@{hasNextPage=$false}}
        }
        $item=@{id="P$n";type='ISSUE';isArchived=$false;project=@{id=$board.id;number=7}
            content=@{id="I$n";number=$n;repository=$repo}
            fieldValues=@{pageInfo=@{hasNextPage=$false};nodes=@(
                @{__typename='ProjectV2ItemFieldSingleSelectValue';name='Backlog';optionId='B';field=@{name='Status';id='S'}}
            )}}
        $row.projectItems=@{nodes=@($item);pageInfo=@{hasNextPage=$false}}
        return @{user=@{login='RoyMatus';projectV2=$board};repository=@{nameWithOwner=$repo.nameWithOwner;issue=$row}}
    }
    foreach ($key in 'subIssues','blockedBy','blocking','linkedBranches','comments','timelineItems','closedByPullRequestsReferences','labels','assignees') {
        $row[$key]=@{nodes=@();pageInfo=@{hasNextPage=$false}}
    }
    if ($n -eq 640) {
        $row.subIssues.nodes=@(@{id='I641';number=641;repository=$repo;state='OPEN'})
    } else { $row.parent=@{id='I640';number=640;repository=$repo;state='OPEN'} }
    if ($s.truncated) { $row.comments.pageInfo.hasNextPage=$true }
    @{repository=@{nameWithOwner=$repo.nameWithOwner;issue=$row}}
}
Export-ModuleMember -Function New-GitHubClient,Invoke-GitHubRest,Invoke-GitHubGraphQL
