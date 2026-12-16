<#
.SYNOPSIS
Inspects the board or reconciles an explicit list of Swypetris issues.
.EXAMPLE
./tools/Sync-IssueProject.ps1 -Inspect
.EXAMPLE
./tools/Sync-IssueProject.ps1 -IssueNumbers 1,2 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$Repository = 'RoyMatus/Swypetris',
    [string]$ProjectOwner = 'RoyMatus',
    [ValidateRange(1, 1000000)][int]$ProjectNumber = 7,
    [string]$OpenStatus = 'Backlog',
    [string]$CompletedStatus = 'Done',
    [int[]]$IssueNumbers,
    [switch]$ReconcileEpic,
    [switch]$Inspect
)

$ErrorActionPreference = 'Stop'
if ($Repository -cne 'RoyMatus/Swypetris' -or $ProjectOwner -cne 'RoyMatus' -or $ProjectNumber -ne 7) {
    throw 'Unexpected Swypetris repository or project.'
}
if ($Inspect) {
    foreach ($name in 'OpenStatus','CompletedStatus','ReconcileEpic','WhatIf','Confirm') {
        if ($PSBoundParameters.ContainsKey($name)) { throw "-Inspect cannot be combined with -$name." }
    }
}
if (!$Inspect -or $PSBoundParameters.ContainsKey('IssueNumbers')) {
    if (!$IssueNumbers.Count -or @($IssueNumbers | Where-Object { $_ -le 0 }).Count -or
        @($IssueNumbers | Sort-Object -Unique).Count -ne $IssueNumbers.Count) {
        throw 'Specify an explicit, unique list of positive -IssueNumbers.'
    }
}
if ($ReconcileEpic -and $IssueNumbers.Count -ne 1) { throw '-ReconcileEpic requires exactly one epic number.' }
if ($OpenStatus -cne 'Backlog' -or $CompletedStatus -cne 'Done') { throw 'Synchronization only repairs Backlog and Done.' }
Import-Module (Join-Path $PSScriptRoot 'GitHub-Api.psm1')
$client = New-GitHubClient -Repository $Repository

function Get-ProjectSnapshot {
    $query = @'
query($owner: String!, $number: Int!, $after: String) {
  user(login: $owner) {
    login
    projectV2(number: $number) {
      id number url
      title
      fields(first: 100) {
        nodes { ... on ProjectV2SingleSelectField { id name options { id name } } }
        pageInfo { hasNextPage }
      }
      views(first: 100) { nodes { number name filter } pageInfo { hasNextPage } }
      items(first: 100, after: $after, archivedStates: [ARCHIVED, NOT_ARCHIVED]) {
        pageInfo { hasNextPage endCursor }
        nodes {
          id
          isArchived
          content { __typename ... on Issue { id number repository { nameWithOwner } } }
          fieldValues(first: 100) {
            nodes { ... on ProjectV2ItemFieldSingleSelectValue { name field { ... on ProjectV2FieldCommon { name } } } }
            pageInfo { hasNextPage }
          }
        }
      }
    }
  }
}
'@
    $items = @()
    $after = $null
    $cursors = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    do {
        try {
            $data = Invoke-GitHubGraphQL -Client $client -Query $query -Variables @{ owner = $ProjectOwner; number = $ProjectNumber; after = $after }
        } catch {
            if ($_.Exception.Message -notmatch 'INSUFFICIENT_SCOPES|FORBIDDEN') { throw }
            throw 'ProjectAccessError: GitHub Project access is unavailable. Use read:project for inspection and project for synchronization.'
        }
        $project = $data.user.projectV2
        if (!$project.id) { throw 'ProjectAccessError: GitHub Project access is unavailable.' }
        if ($data.user.login -cne $ProjectOwner -or $project.number -ne 7 -or
            $project.url -cne 'https://github.com/users/RoyMatus/projects/7' -or $project.id -cne 'PVT_kwHOAPYCks4Bk5rX') {
            throw 'Unexpected project identity.'
        }
        foreach ($page in $project.views,$project.fields,$project.items) {
            if ($page.pageInfo.hasNextPage -isnot [bool] -or $null -eq $page.nodes) { throw 'Incomplete project page.' }
        }
        foreach ($item in $project.items.nodes) {
            if (!$item.id -or !$item.content.__typename -or $item.content.__typename -eq 'RedactedProjectV2Item' -or
                $item.fieldValues.pageInfo.hasNextPage -isnot [bool]) { throw 'Inaccessible project item.' }
        }
        if ($project.views.pageInfo.hasNextPage) { throw 'More than 100 project views exist; refusing to report incomplete filters.' }
        if ($project.fields.pageInfo.hasNextPage) { throw 'More than 100 project fields exist; refusing to inspect an incomplete schema.' }
        if (@($project.items.nodes | Where-Object { $_.fieldValues.pageInfo.hasNextPage }).Count) { throw 'More than 100 item field values exist; refusing to assess incomplete statuses.' }
        $items += @($project.items.nodes | Where-Object { $_ })
        $next = $project.items.pageInfo.endCursor
        if ($project.items.pageInfo.hasNextPage -and (!$next -or !$cursors.Add($next))) { throw 'Project pagination did not advance.' }
        $after = $next
    } while ($project.items.pageInfo.hasNextPage)
    [pscustomobject]@{ Id = $project.id; Title = $project.title; Items = $items; Views = @($project.views.nodes); Fields = @($project.fields.nodes) }
}

function Get-ItemStatus($Item) {
    ($Item.fieldValues.nodes | Where-Object { $_.field.name -eq 'Status' } | Select-Object -First 1).name
}

# The board-wide path is strictly read-only. Scoped inspection returns the full graph.
if (!$IssueNumbers) {
    $snapshot = Get-ProjectSnapshot
    $status = @($snapshot.Fields | Where-Object name -ceq 'Status')
    if ($status.Count -ne 1 -or @($status[0].options | Where-Object name -ceq $OpenStatus).Count -ne 1) {
        throw 'Expected a single-select Status field with a Backlog option.'
    }
    $issues = @(Invoke-GitHubRestPaged -Client $client -Path 'issues?state=open' | Where-Object { !$_.pull_request })
    $missing = @()
    $archived = @()
    $stale = @()
    $unset = @()
    foreach ($issue in $issues) {
        $items = @($snapshot.Items | Where-Object { $_.content.id -ceq $issue.node_id })
        if ($items.Count -gt 1) { throw "Duplicate project items for issue #$($issue.number)." }
        if (!$items.Count) { $missing += $issue.number; continue }
        if ($items[0].isArchived) { $archived += $issue.number }
        $value = Get-ItemStatus $items[0]
        if (!$value) { $unset += $issue.number }
        elseif ($value -ceq $CompletedStatus) { $stale += $issue.number }
    }
    return [pscustomobject]@{
        Project="$ProjectOwner/$ProjectNumber"; OpenIssueCount=$issues.Count; Views=$snapshot.Views
        MissingIssues=$missing; ArchivedOpenIssues=$archived; RemainingIssues=$missing+$archived
        StaleCompletedIssues=$stale; MissingStatusIssues=$unset; RemainingStatusIssues=$stale+$unset
    }
}

Import-Module (Join-Path $PSScriptRoot 'harness/IssueGraph.psm1')
if ($Inspect) { return Get-IssueGraph -Client $client -IssueNumbers $IssueNumbers -IncludeContent }

function Read-SyncRows([int[]]$Numbers) {
    # PowerShell applies WhatIf to property reads such as ForEach-Object Number.
    # Keep that preference on the writer and isolate the read-only graph call.
    $WhatIfPreference = $false
    $ConfirmPreference = 'None'
    $graph = Get-IssueGraph -Client $client -IssueNumbers $Numbers -IncludeContent
    if ($graph.ProjectAccessError) { throw $graph.ProjectAccessError }
    # Parents or dependencies outside the allowlist are not additional write targets.
    if ($graph.Schema -ne 1 -or $graph.Repository -cne $Repository -or $graph.ProjectReadError -or
        $graph.Issues.Count -ne $Numbers.Count -or !$graph.Relations -or $graph.Relations.Findings.Count -or
        (!$graph.Complete -and !$graph.Relations.OutsideScope.Count)) {
        throw 'Incomplete issue graph or invalid relationships.'
    }
    foreach ($number in $Numbers) {
        $matches = @($graph.Issues | Where-Object Number -eq $number)
        $row = $matches[0]
        if ($matches.Count -ne 1 -or !$row.Complete -or !$row.NodeId -or !$row.UpdatedAt -or
            $row.Repository -cne $Repository -or $row.State -cnotin @('open','closed') -or
            $row.Project.id -cne 'PVT_kwHOAPYCks4Bk5rX' -or $row.Project.number -ne 7 -or
            $row.Project.url -cne 'https://github.com/users/RoyMatus/projects/7' -or
            !$row.FieldAvailability.Project -or ($row.ProjectItemId -and $row.ProjectArchived -isnot [bool])) {
            throw "Incomplete or foreign issue or Project identity for #$number."
        }
        $row
    }
}

function Assert-DeliveredIssue($Issue) {
    $merged = @($Issue.ClosingPullRequests | Where-Object {
        $_.id -and $_.number -gt 0 -and $_.state -ceq 'MERGED' -and $_.merged -is [bool] -and $_.merged -and
        $_.mergedAt -and $_.mergeCommit.oid -cmatch '^[a-f0-9]{40}$' -and $_.baseRefName -ceq 'main' -and
        $_.repository.nameWithOwner -ceq $Repository -and $_.url -ceq "https://github.com/$Repository/pull/$($_.number)"
    })
    if ($Issue.State -cne 'closed' -or $Issue.StateReason -cne 'completed' -or $Issue.Children.Count -or
        $merged.Count -ne 1 -or $Issue.ProjectStatus -ceq 'On Hold') {
        throw "Unverified delivery for #$($Issue.Number). Expected completed closure and a native merged main PR."
    }
}

# Pure plan over verified issue facts. Re-evaluated before and after each mutation.
function New-SyncPlan($Issue, $Children) {
    $number = $Issue.Number
    $status = @($Issue.Fields | Where-Object name -ceq 'Status')
    if (!$Issue.FieldAvailability.Status -or $status.Count -ne 1 -or !$status[0].id) { throw "Invalid Status field for #$number." }
    $field = $status[0]
    $open = @($field.options | Where-Object name -ceq $OpenStatus)
    $done = @($field.options | Where-Object name -ceq $CompletedStatus)
    if ($open.Count -ne 1 -or $done.Count -ne 1 -or !$open[0].id -or !$done[0].id -or $open[0].id -ceq $done[0].id) {
        throw "Invalid Status field options for #$number."
    }
    $actions = @()
    $target = $null
    if ($Issue.ProjectStatus -cne 'On Hold' -and $Issue.StateReason -cne 'not_planned') {
        if ($Issue.State -ceq 'closed') {
            if ($ReconcileEpic) {
                if ($Issue.StateReason -cne 'completed' -or !$Children.Count -or $Children.Count -ne $Issue.Children.Count) {
                    throw 'Epic delivery requires a completed epic and every native child.'
                }
                foreach ($child in $Children) {
                    if ($child.ParentIssue -ne $number -or $child.Number -notin $Issue.Children) { throw 'Invalid epic relationship.' }
                    Assert-DeliveredIssue $child
                }
            } elseif ($Issue.Children.Count) { throw "Use -ReconcileEpic separately for #$number." }
            else { Assert-DeliveredIssue $Issue }
            $target = $done[0]
        } elseif ($ReconcileEpic) { throw 'Open epic delivery has not been confirmed.' }
        elseif (!$Issue.ProjectStatus -or $Issue.ProjectStatus -ceq $CompletedStatus) { $target = $open[0] }
        if (!$Issue.ProjectItemId) { $actions += 'Add' }
        elseif ($Issue.ProjectArchived) { $actions += 'Unarchive' }
        if ($target -and $target.name -cne $Issue.ProjectStatus) { $actions += 'SetStatus' }
    }
    $facts = [ordered]@{
        node=$Issue.NodeId; state=$Issue.State; reason=$Issue.StateReason; labels=$Issue.Labels
        parent=$Issue.ParentIssue; children=$Issue.Children; closing=$Issue.ClosingPullRequests
        field=$field.id; backlog=$open[0].id; done=$done[0].id
        proofs=@($Children | Where-Object { $_ } | Select-Object Number,NodeId,UpdatedAt,ClosingPullRequests)
    }
    [pscustomobject]@{
        Number=$number; NodeId=$Issue.NodeId; ProjectId=$Issue.Project.id; State=$Issue.State
        ItemId=$Issue.ProjectItemId; Archived=$Issue.ProjectArchived; Status=$Issue.ProjectStatus
        UpdatedAt=$Issue.UpdatedAt; Facts=($facts | ConvertTo-Json -Depth 10 -Compress)
        Actions=$actions; Target=$target.name; OptionId=$target.id; FieldId=$field.id; Views=$Issue.Views
    }
}

function Read-SyncPlan([int[]]$Numbers) {
    $rows = @(Read-SyncRows $Numbers)
    foreach ($row in $rows) {
        $children = @()
        if ($ReconcileEpic -and $row.Children.Count) { $children = @(Read-SyncRows $row.Children) }
        New-SyncPlan $row $children
    }
}

$addMutation = @'
mutation($project: ID!, $content: ID!) {
  addProjectV2ItemById(input: { projectId: $project, contentId: $content }) { item { id } }
}
'@
$unarchiveMutation = @'
mutation($project: ID!, $item: ID!) {
  unarchiveProjectV2Item(input: { projectId: $project, itemId: $item }) { item { id } }
}
'@
$statusMutation = @'
mutation($project: ID!, $item: ID!, $field: ID!, $option: String!) {
  updateProjectV2ItemFieldValue(input: {
    projectId: $project, itemId: $item, fieldId: $field,
    value: { singleSelectOptionId: $option }
  }) { projectV2Item { id } }
}
'@
function Invoke-SyncAction($Plan, $Action) {
    $fresh = Read-SyncPlan @($Plan.Number)
    if ($fresh.Facts -cne $Plan.Facts -or $fresh.UpdatedAt -ne $Plan.UpdatedAt -or
        $fresh.ItemId -cne $Plan.ItemId -or $fresh.Archived -ne $Plan.Archived -or
        $fresh.Status -cne $Plan.Status -or $fresh.Actions[0] -cne $Action) {
        throw "Issue or Project state changed before $Action on #$($Plan.Number)."
    }
    $variables = @{project=$Plan.ProjectId}
    $mutation = switch ($Action) {
        'Add' { $variables.content=$Plan.NodeId; $addMutation }
        'Unarchive' { $variables.item=$Plan.ItemId; $unarchiveMutation }
        'SetStatus' {
            $variables.item=$Plan.ItemId
            $variables.field=$Plan.FieldId
            $variables.option=$Plan.OptionId
            $statusMutation
        }
        default { throw 'Unexpected Project action.' }
    }
    try { $null = Invoke-GitHubGraphQL -Client $client -Query $mutation -Variables $variables }
    catch {
        if ($_.Exception.Message -match 'INSUFFICIENT_SCOPES|FORBIDDEN|ProjectAccessError') {
            throw 'ProjectAccessError: Project write access is unavailable.'
        }
        if ($_.Exception -isnot [System.Net.Http.HttpRequestException] -and
            $_.Exception -isnot [System.OperationCanceledException] -and
            $_.Exception.Message -notmatch 'timeout|timed out|connection reset') { throw }
        # The server may have applied the request. Read before deciding, never retry blindly.
    }
    $actual = Read-SyncPlan @($Plan.Number)
    if ($actual.Facts -cne $Plan.Facts -or !$actual.ItemId -or $actual.Archived -or
        ($Action -ne 'Add' -and $actual.ItemId -cne $Plan.ItemId) -or
        ($Action -eq 'SetStatus' -and $actual.Status -cne $Plan.Target) -or
        ($Action -eq 'Unarchive' -and $actual.Status -cne $Plan.Status) -or
        ($Action -eq 'Add' -and $actual.Status -and $actual.Status -cne $Plan.Target)) {
        throw "$Action was not confirmed for #$($Plan.Number)."
    }
    $actual
}

# Materialize every precondition before the first write, including later targets.
$plans = @(Read-SyncPlan $IssueNumbers)
$confirmed = @()
$remaining = @()
$preview = @()
foreach ($plan in $plans) {
    $current = $plan
    foreach ($action in $plan.Actions) {
        if (!$WhatIfPreference -and $action -notin $current.Actions) { continue }
        $description = if ($action -eq 'SetStatus') { "Set Status to $($plan.Target)" } else { "$action Project membership" }
        $preview += [pscustomobject]@{ Number=$plan.Number; Action=$action; Target=$plan.Target }
        if (!$PSCmdlet.ShouldProcess("$Repository#$($plan.Number) -> $ProjectOwner/$ProjectNumber",$description)) {
            if ($WhatIfPreference) { continue }
            break
        }
        try {
            $current = Invoke-SyncAction $current $action
            $confirmed += "#$($plan.Number)/$action"
        } catch {
            throw "$($_.Exception.Message) Confirmed operations [$($confirmed -join ', ')]. Reinspect before resuming the named scope."
        }
    }
    $remaining += $current
}
[pscustomobject]@{
    Project="$ProjectOwner/$ProjectNumber"; Actions=$preview; Confirmed=$confirmed
    OpenIssueCount=@($plans | Where-Object State -eq 'open').Count
    MissingIssues=@($plans | Where-Object { !$_.ItemId } | ForEach-Object { $_.Number })
    ArchivedOpenIssues=@($plans | Where-Object { $_.State -eq 'open' -and $_.Archived } | ForEach-Object { $_.Number })
    StaleCompletedIssues=@($plans | Where-Object { $_.State -eq 'open' -and $_.Status -eq $CompletedStatus } | ForEach-Object { $_.Number })
    MissingStatusIssues=@($plans | Where-Object { !$_.Status } | ForEach-Object { $_.Number })
    RemainingIssues=@($remaining | Where-Object { !$_.ItemId -or $_.Archived } | ForEach-Object { $_.Number })
    RemainingStatusIssues=@($remaining | Where-Object { 'SetStatus' -in $_.Actions } | ForEach-Object { $_.Number })
    Views=$plans[0].Views
}
