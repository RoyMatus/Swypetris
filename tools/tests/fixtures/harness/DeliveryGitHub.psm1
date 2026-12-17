# In-memory service for a disposable copy of the public commands.
function New-GitHubClient($Repository) { @{Repository=$Repository} }
function Invoke-GitHubRestPaged($Client,$Path) {
    if ($Path -notlike 'pulls?state=open*') { throw "Unexpected list $Path" }
}
function Invoke-GitHubRest($Client,$Method,$Path,$Body) {
    $s=$global:deliveryScenario
    if ($Method -eq 'Get') {
        switch ($Path) {
            'pulls/91' { return $s.pr }
            'git/ref/heads/main' {
                $s.reads++
                if ($s.late -and $s.reads -gt 1) { return @{object=@{sha='e'*40}} }
                return @{object=@{sha=$s.remote}}
            }
            default { if ($Path -notmatch 'check-runs|/status') { throw "Unexpected read $Path" } }
        }
        return
    }
    $s.writes+=$Path
    if ($Path -eq 'pulls/91/merge' -and $Method -eq 'Put') {
        if ($Body.merge_method -ne 'squash' -or $Body.sha -cne $s.pr.head.sha -or $s.pr.merged) { throw 'Unexpected merge' }
        $s.pr.merged=$true; $s.pr.state='closed'
        $s.pr.merge_commit_sha=$s.remote='d'*40
        return @{merged=$true;sha=$s.remote}
    }
    if ($Method -eq 'Post' -and $Path -match '^issues/(170|171)/comments$') {
        $n=[int]$Matches[1]
        $s.comments[$n]+=@(@{id="C$n";body=$Body.body;author=@{login='RoyMatus'}})
        if ($s.loseAck) { throw 'Comment committed but response lost' }
        return
    }
    throw "Unexpected write $Path"
}
function Get-GitHubRequiredChecks {}
function Get-GitHubPullRequestBlockers { if (!$global:deliveryScenario.pr.mergeable) { 'blocked' } }
function Assert-GitHubPullRequestReady { if (!$global:deliveryScenario.pr.mergeable) { throw 'blocked' } }

function New-Page([object[]]$Nodes=@()) { @{nodes=$Nodes;pageInfo=@{hasNextPage=$false}} }
function Invoke-GitHubGraphQL($Client,$Query,$Variables) {
    $s=$global:deliveryScenario
    $n=[int]$Variables.number
    $repo=@{nameWithOwner='RoyMatus/Swypetris'}
    $pr=$s.pr
    $viewer=@{login='RoyMatus'}
    if ($Query -match 'updateProjectV2ItemFieldValue') {
        $s.writes+="status/$($Variables.item)"
        if ($Variables.project -cne 'PVT_kwHOAPYCks4Bk5rX' -or $Variables.field -cne 'Status' -or
            $Variables.option -cne 'Done' -or $Variables.item -notmatch '^card(170|171)$') { throw 'Unexpected Project write' }
        $s.status[[int]$Matches[1]]='Done'
        if ($s.loseAck) { throw 'Card committed but response lost' }
        return
    }
    if ($Query -match 'pullRequest\(number:') {
        $links=@(foreach ($id in $s.closes) { @{number=$id;repository=$repo;parent=$s.parent} })
        return @{viewer=$viewer;repository=@{nameWithOwner=$repo.nameWithOwner;pullRequest=@{
            number=91;headRefName=$pr.head.ref;headRefOid=$pr.head.sha;baseRefName='main';baseRefOid=$pr.base.sha
            headRef=@{name=$pr.head.ref;target=@{oid=$pr.head.sha}};closingIssuesReferences=New-Page $links
        }}}
    }
    if ($Query -eq 'query { viewer { login } }') { return @{viewer=$viewer} }
    if ($n -notin 160,170,171) { throw 'Unexpected issue read' }
    $issue=@{id="I$n";number=$n;repository=$repo}
    if ($Query -match 'VerifiedIssueProject') {
        $field=@{id='Status';name='Status';dataType='SINGLE_SELECT';options=@(
            @{name='Testing';id='Testing'},@{name='Done';id='Done'}
        )}
        $project=@{id='PVT_kwHOAPYCks4Bk5rX';number=7;url='https://github.com/users/RoyMatus/projects/7'
            fields=New-Page @($field);views=New-Page}
        $value=@{__typename='ProjectV2ItemFieldSingleSelectValue';field=$field;name=$s.status[$n];optionId=$s.status[$n]}
        $card=@{id="card$n";type='ISSUE';isArchived=$false;project=$project;content=$issue.Clone();fieldValues=New-Page @($value)}
        $issue.projectItems=New-Page @($card)
        return @{user=@{login='RoyMatus';projectV2=$project};repository=@{nameWithOwner=$repo.nameWithOwner;issue=$issue}}
    }
    $issue.url="https://github.com/RoyMatus/Swypetris/issues/$n"
    $issue.updatedAt='2026-01-01'; $issue.state='OPEN'
    foreach ($key in 'subIssues','blockedBy','blocking','assignees','labels','comments','linkedBranches','closedByPullRequestsReferences','timelineItems') {
        $issue[$key]=New-Page
    }
    if ($n -eq 160) {
        $issue.subIssues=New-Page @(foreach ($id in $s.closes) { @{id="I$id";number=$id;repository=$repo} })
        $ref=@{name=$pr.head.ref;target=@{oid=$pr.head.sha}}
    } else {
        $issue.parent=$s.parent
        $ref=@{name="codex/$n-work";target=@{oid='b'*40}}
        $issue.comments=New-Page $s.comments[$n]
        if ($s.broken) { $issue.comments.pageInfo.hasNextPage=$true }
        $closing=@{id='PR91';number=91;url=$pr.html_url;state='OPEN';merged=$pr.merged;repository=$repo
            headRefOid=$pr.head.sha;baseRefName='main'}
        if ($pr.merged) {
            $issue.state='CLOSED'; $issue.stateReason='COMPLETED'
            $closing.state='MERGED'; $closing.mergedAt='2026-01-01'; $closing.mergeCommit=@{oid=$s.remote}
        }
        $issue.closedByPullRequestsReferences=New-Page @($closing)
    }
    $issue.linkedBranches=New-Page @(@{id="L$n";ref=$ref})
    @{repository=@{nameWithOwner=$repo.nameWithOwner;issue=$issue}}
}
Export-ModuleMember -Function New-GitHubClient,Invoke-GitHubRest,Invoke-GitHubRestPaged,Invoke-GitHubGraphQL,Get-GitHubRequiredChecks,Get-GitHubPullRequestBlockers,Assert-GitHubPullRequestReady
