# Read-only GitHub issue facts. No query text or credentials belong in the returned snapshot.
Import-Module (Join-Path $PSScriptRoot '../GitHub-Api.psm1')
Import-Module (Join-Path $PSScriptRoot 'ProjectReader.psm1')
Import-Module (Join-Path $PSScriptRoot 'IssueRelations.psm1')

$script:repository = 'RoyMatus/Swypetris'
$script:issueRef = 'id number state repository { nameWithOwner }'
$script:prRef = 'id number url state merged mergedAt mergeCommit { oid } headRefOid baseRefName repository { nameWithOwner }'
$script:connections = [ordered]@{
    subIssues = $script:issueRef
    blockedBy = $script:issueRef
    blocking = $script:issueRef
    assignees = 'id login'
    labels = 'id name'
    comments = 'id body url createdAt updatedAt author { login }'
    linkedBranches = 'id ref { name target { oid } }'
    closedByPullRequestsReferences = $script:prRef
    timelineItems = @"
        ... on CrossReferencedEvent { id source { __typename ... on PullRequest { $script:prRef } } }
        ... on ConnectedEvent { id subject { __typename ... on PullRequest { $script:prRef } } }
"@
}

function Read-IssuePage($Client, $Number, $Connection, $Cursor) {
    $parts = foreach ($key in $script:connections.Keys) {
        if ($Connection -and $Connection -cne $key) { continue }
        $arguments = switch ($key) {
            'closedByPullRequestsReferences' { ', includeClosedPrs: true' }
            'timelineItems' { ', itemTypes: [CROSS_REFERENCED_EVENT, CONNECTED_EVENT]' }
        }
        "$key(first: 100, after: " + '$after' + "$arguments) { nodes { $($script:connections[$key]) } pageInfo { hasNextPage endCursor } }"
    }
    $query = @'
query($number:Int!, $after:String) {
  repository(owner:"RoyMatus", name:"Swypetris") {
    nameWithOwner
    issue(number:$number) {
      id databaseId number url title body state stateReason updatedAt repository { nameWithOwner }
      milestone { number title state }
      parent { id number state repository { nameWithOwner } }
      CONNECTIONS
    }
  }
}
'@
    try {
        $data = Invoke-GitHubGraphQL -Client $Client -Query ($query.Replace('CONNECTIONS', ($parts -join ' '))) -Variables @{number=$Number;after=$Cursor}
    } catch {
        if ($_.Exception.Message -match 'RATE_LIMITED|rate limit|429') { throw 'IssueReadError: rate limited' }
        throw 'IssueReadError: GitHub query unavailable'
    }
    $issue = $data.repository.issue
    if ($data.repository.nameWithOwner -cne $script:repository -or $issue.repository.nameWithOwner -cne $script:repository -or
        !$issue.id -or $issue.number -ne $Number -or !$issue.updatedAt -or $issue.state -cnotin @('OPEN','CLOSED') -or
        $issue.url -cne "https://github.com/$script:repository/issues/$Number") {
        throw "Missing or foreign issue identity for #$Number."
    }
    $issue
}

function Read-IssueFacts($Client, $Number, $IncludeContent) {
    $issue = Read-IssuePage $Client $Number
    $all = @{}
    foreach ($key in $script:connections.Keys) {
        $page = $issue.$key
        $cursors = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $nodes = [Collections.Generic.List[object]]::new()
        while ($true) {
            if ($null -eq $page.nodes -or $page.pageInfo.hasNextPage -isnot [bool]) {
                throw "Incomplete $key pagination for #$Number."
            }
            foreach ($node in $page.nodes) {
                if (!$node.id -or !$ids.Add($node.id)) { throw "Inaccessible or duplicate $key node during pagination for #$Number." }
                $nodes.Add($node)
            }
            if (!$page.pageInfo.hasNextPage) { break }
            $cursor = $page.pageInfo.endCursor
            if (!$cursor -or !$cursors.Add($cursor)) { throw "Stalled $key pagination for #$Number." }
            $next = Read-IssuePage $Client $Number $key $cursor
            if ($next.id -cne $issue.id -or $next.updatedAt -ne $issue.updatedAt) { throw "Issue #$Number changed during pagination." }
            $page = $next.$key
        }
        $all[$key] = $nodes.ToArray()
    }
    foreach ($ref in @($issue.parent) + $all.subIssues + $all.blockedBy + $all.blocking) {
        if ($null -ne $ref -and (!$ref.number -or $ref.repository.nameWithOwner -cne $script:repository)) {
            throw "Foreign or inaccessible issue relationship on #$Number."
        }
    }
    $prs = [ordered]@{}
    foreach ($pr in $all.closedByPullRequestsReferences) { $prs[$pr.id] = $pr }
    foreach ($event in $all.timelineItems) {
        $ref = if ($event.source) { $event.source } else { $event.subject }
        if (!$ref.__typename) { throw "Inaccessible timeline content on #$Number." }
        if ($ref.__typename -eq 'PullRequest') { $prs[$ref.id] = $ref }
    }
    $row = [ordered]@{
        Issue="$script:repository#$Number"; Number=$Number; NodeId=$issue.id; DatabaseId=$issue.databaseId
        Title=$issue.title; State=$issue.state.ToLowerInvariant(); StateReason=$issue.stateReason?.ToLowerInvariant()
        UpdatedAt=$issue.updatedAt; ReadError=$null; Repository=$script:repository
        Labels=@($all.labels | ForEach-Object name); Assignees=@($all.assignees | ForEach-Object login)
        Milestone=$issue.milestone.title; MilestoneNumber=$issue.milestone.number; ParentIssue=$issue.parent.number
        Children=@($all.subIssues | ForEach-Object number); BlockedBy=@($all.blockedBy | ForEach-Object number)
        Blocking=@($all.blocking | ForEach-Object number)
        LinkedBranches=@($all.linkedBranches | Where-Object { $_.ref } | ForEach-Object { $_.ref.name })
        BranchRecords=$all.linkedBranches; ClosingPullRequests=$all.closedByPullRequestsReferences
        PullRequests=@($prs.Values); CommentCount=$all.comments.Count
    }
    if ($IncludeContent) {
        $row.Body=$issue.body
        $row.Comments=@($all.comments | ForEach-Object {
            [pscustomobject]@{Id=$_.id;Author=$_.author.login;Body=$_.body;CreatedAt=$_.createdAt;UpdatedAt=$_.updatedAt;Url=$_.url}
        })
    }
    $row
}

function Read-PartialIssue($Client, $Number, $Reason) {
    $row = [ordered]@{Number=$Number; Issue="$script:repository#$Number"; ReadError=$Reason; Repository=$script:repository}
    try { $rest = Invoke-GitHubRest -Client $Client -Method Get -Path "issues/$Number" }
    catch { return $row }
    if ($rest.pull_request -or !$rest.node_id -or $rest.number -ne $Number -or
        $rest.html_url -cne "https://github.com/$script:repository/issues/$Number") { throw 'REST issue identity mismatch.' }
    $row.Title=$rest.title
    $row.NodeId=$rest.node_id
    $row.State=$rest.state
    $row.StateReason=$rest.state_reason
    $row.UpdatedAt=$rest.updated_at
    $row
}

function Get-IssueGraph {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Client, [Parameter(Mandatory)][int[]]$IssueNumbers,
          [switch]$IncludeContent, [switch]$SkipProject)

    if ($Client.Repository -cne $script:repository -or !$IssueNumbers.Count -or
        @($IssueNumbers | Where-Object { $_ -le 0 }).Count -or
        @($IssueNumbers | Sort-Object -Unique).Count -ne $IssueNumbers.Count) { throw 'Invalid repository or issue allowlist.' }
    $accessError = $Client.ProjectAccessError
    $projectReadError = $null
    $transportError = $null
    $rows = foreach ($number in $IssueNumbers) {
        if (!$transportError) {
            try { $row = Read-IssueFacts $Client $number $IncludeContent }
            catch {
                if ($_.Exception.Message -notlike 'IssueReadError:*') { throw }
                $transportError = $_.Exception.Message
            }
        }
        if ($transportError) { $row = Read-PartialIssue $Client $number $transportError }
        $board = $null
        if (!$SkipProject -and !$accessError -and !$transportError -and !$projectReadError) {
            try { $board = Get-VerifiedIssueProject -Client $Client -IssueNumber $number -IssueId $row.NodeId }
            catch {
                if ($_.Exception.Message -like 'ProjectAccessError:*') { $accessError = $_.Exception.Message }
                elseif ($_.Exception.Message -match 'RATE_LIMITED|rate limit|429') { $projectReadError = 'Project read rate limited' }
                elseif ($_.Exception -is [System.Net.Http.HttpRequestException] -or
                        $_.Exception -is [System.TimeoutException]) { $projectReadError = 'Project transport unavailable' }
                else { throw }
            }
        }
        $item = $board.Item
        $availability = [ordered]@{Issue=(!$row.ReadError); Project=($null -ne $board); Comments=(!$row.ReadError -and $IncludeContent)}
        foreach ($name in 'Status','Work Type','Priority','Testing') {
            $availability[$name] = ($null -ne $board -and @($board.Fields | Where-Object name -ceq $name).Count -eq 1)
        }
        $values = @{}
        foreach ($field in $item.fieldValues.nodes) {
            if ($field.field.name -cin @('Status','Work Type','Priority','Testing')) {
                if ($values.ContainsKey($field.field.name)) { throw 'Duplicate project field value.' }
                $values[$field.field.name] = $field.name
            }
        }
        $row.Project=$board.Project
        $row.ProjectItemId=$item.id
        $row.ProjectArchived=$item.isArchived
        $row.ProjectStatus=$values.Status
        $row.ProjectWorkType=$values['Work Type']
        $row.ProjectPriority=$values.Priority
        $row.ProjectTesting=$values.Testing
        $row.ProjectAccessError=$accessError
        $row.ProjectReadError=$projectReadError
        $row.FieldAvailability=[pscustomobject]$availability
        $row.Views=@($board.Views | Where-Object { $_ })
        $row.Fields=@($board.Fields | Where-Object { $_ })
        $row.CapturedUtc=[datetime]::UtcNow.ToString('o')
        $row.Complete=(!$row.ReadError -and ($SkipProject -or $null -ne $board))
        [pscustomobject]$row
    }
    $rows = @($rows)
    $known = @($rows | Where-Object { !$_.ReadError })
    $relations = if ($known.Count) { Test-IssueRelations -Issues $known }
    [pscustomobject]@{
        Schema=1; Repository=$script:repository; Issues=$rows; CapturedUtc=[datetime]::UtcNow.ToString('o')
        Complete=(!@($rows | Where-Object { !$_.Complete }).Count -and $relations.Complete)
        ProjectAccessError=$accessError; ProjectReadError=$projectReadError
        Relations=$relations; ProjectSkipped=[bool]$SkipProject
        StaleClosedIssues=@($known | Where-Object {
            $_.FieldAvailability.Project -and $_.State -eq 'closed' -and $_.StateReason -eq 'completed' -and
            $_.ProjectStatus -notin @('Done','On Hold')
        } | ForEach-Object Number)
    }
}
Export-ModuleMember -Function Get-IssueGraph
