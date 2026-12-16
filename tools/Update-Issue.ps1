<#[
.SYNOPSIS
Updates a Swypetris issue and its GitHub Project fields through the GitHub API.
.EXAMPLE
./tools/Update-Issue.ps1 -IssueNumber 70 -Status 'In Progress' -WorkType Design -Priority Medium
.EXAMPLE
./tools/Update-Issue.ps1 -IssueNumber 70 -Status Testing -Comment 'Verified on emulator-5554.' -WhatIf
.EXAMPLE
./tools/Update-Issue.ps1 -IssueNumber 39 -Inspect -IncludeContent
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateRange(1, 1000000)][int]$IssueNumber,
    [string]$Repository = 'RoyMatus/Swypetris',
    [ValidateRange(1, 1000000)][int]$ProjectNumber = 7,
    [string]$Status,
    [string]$WorkType,
    [string]$Priority,
    [string[]]$AddLabels,
    [string[]]$AddAssignees,
    [ValidateRange(1, 1000000)][int]$MilestoneNumber,
    [string]$MilestoneTitle,
    [int]$ParentIssueNumber,
    [int[]]$BlockedByIssueNumbers,
    [int[]]$BlocksIssueNumbers,
    [string]$CreateLinkedBranch,
    [ValidateSet('open', 'closed')][string]$State,
    [string]$Comment,
    [string]$PullRequestUrl,
    [switch]$Inspect,
    [switch]$IncludeContent,
    [switch]$ListOptions
)

$ErrorActionPreference = 'Stop'
if (($IncludeContent -or $ListOptions) -and -not $Inspect) {
    throw '-IncludeContent and -ListOptions require -Inspect.'
}
if ($Repository -cne 'RoyMatus/Swypetris' -or $ProjectNumber -ne 7) { throw 'Unexpected Swypetris repository or project.' }
Import-Module (Join-Path $PSScriptRoot 'GitHub-Api.psm1') -Force
$client = New-GitHubClient -Repository $Repository

Import-Module (Join-Path $PSScriptRoot 'harness/ProjectReader.psm1')
Import-Module (Join-Path $PSScriptRoot 'harness/IssueGraph.psm1')

function Get-ProjectValues {
    $board = Get-VerifiedIssueProject -Client $client -IssueNumber $IssueNumber -IssueId $issue.node_id
    $item = $board.Item
    if (!$item.id -or $item.isArchived) { throw 'No active item for this issue in the verified project.' }
    $values = @{}
    foreach ($value in $item.fieldValues.nodes) {
        if ($value.field.name -in @('Status', 'Work Type', 'Priority')) { $values[$value.field.name] = $value.name }
    }
    return [pscustomobject]@{
        Item = $item
        Fields = $board.Fields
        Status = $values['Status']
        WorkType = $values['Work Type']
        Priority = $values['Priority']
    }
}

if ($Inspect) {
    $graph = Get-IssueGraph -Client $client -IssueNumbers $IssueNumber -IncludeContent:$IncludeContent
    $inspection = $graph.Issues[0]
    $milestones = @()
    $labels = @()
    if ($ListOptions -and !$inspection.ReadError) {
        $milestones = @(Invoke-GitHubRestPaged -Client $client -Path 'milestones?state=all')
        $labels = @(Invoke-GitHubRestPaged -Client $client -Path 'labels')
    }
    $inspection | Add-Member -NotePropertyMembers @{
        AvailableMilestones = @($milestones | ForEach-Object { "#$($_.number) $($_.title) [$($_.state); $($_.description)]" })
        AvailableLabels = @($labels | ForEach-Object name)
        Relations = $graph.Relations
    }
    return $inspection
}
$issue = Invoke-GitHubRest -Client $client -Method Get -Path "issues/$IssueNumber"
if (!$issue.id -or $issue.pull_request -or $issue.number -ne $IssueNumber -or
    $issue.html_url -cne "https://github.com/$Repository/issues/$IssueNumber") { throw 'Issue target identity mismatch.' }
if ($MilestoneTitle) { $milestones = @(Invoke-GitHubRestPaged -Client $client -Path 'milestones?state=all') }
if ($MilestoneTitle -and $PSBoundParameters.ContainsKey('MilestoneNumber')) {
    throw 'Specify MilestoneTitle or MilestoneNumber, not both.'
}
if ($MilestoneTitle) {
    $match = @($milestones | Where-Object title -eq $MilestoneTitle)
    if ($match.Count -ne 1) { throw "Expected one milestone titled '$MilestoneTitle'; found $($match.Count)." }
    $MilestoneNumber = $match[0].number
}
if ($State -eq 'closed' -and !$PullRequestUrl) {
    throw 'Closing an issue requires -PullRequestUrl for the closing comment.'
}

$projectUpdates = @{ Status = $Status; 'Work Type' = $WorkType; Priority = $Priority }
if (@($projectUpdates.Values | Where-Object { $_ }).Count -gt 0) {
    $values = Get-ProjectValues
    $projectId = $values.Item.project.id
    $itemId = $values.Item.id
    $fields = $values.Fields
    $updateMutation = @'
mutation($project: ID!, $item: ID!, $field: ID!, $option: String!) {
  updateProjectV2ItemFieldValue(input: {
    projectId: $project, itemId: $item, fieldId: $field,
    value: { singleSelectOptionId: $option }
  }) { projectV2Item { id } }
}
'@
    $requestedFields = @()
    foreach ($fieldName in @('Status', 'Work Type', 'Priority')) {
        $wanted = $projectUpdates[$fieldName]
        if (!$wanted) { continue }
        $field = @($fields | Where-Object name -eq $fieldName)
        if ($field.Count -ne 1) { throw "Project field '$fieldName' was not found or is not a single-select field." }
        $option = @($field[0].options | Where-Object name -eq $wanted)
        if ($option.Count -ne 1) {
            $available = ($field[0].options | ForEach-Object name) -join ', '
            throw "Invalid $fieldName '$wanted'. Available values: $available"
        }
        $requestedFields += [pscustomobject]@{ Name = $fieldName; Value = $wanted; FieldId = $field[0].id; OptionId = $option[0].id }
    }
    foreach ($requested in $requestedFields) {
        if (!$PSCmdlet.ShouldProcess("$Repository#$IssueNumber", "Set project $($requested.Name) to $($requested.Value)")) { continue }
        try {
            $null = Invoke-GitHubGraphQL -Client $client -Query $updateMutation -Variables @{ project = $projectId; item = $itemId; field = $requested.FieldId; option = $requested.OptionId }
        } catch {
            if ($_.Exception.Message -notmatch 'INSUFFICIENT_SCOPES') { throw }
            throw 'GitHub Project update requires GH_TOKEN with the project scope.'
        }
        $actual = Get-ProjectValues
        $actualValue = switch ($requested.Name) { 'Status' { $actual.Status } 'Work Type' { $actual.WorkType } 'Priority' { $actual.Priority } }
        if ($actualValue -ne $requested.Value) { throw "Project $($requested.Name) update was not confirmed: expected '$($requested.Value)', got '$actualValue'." }
        Write-Output "Project $($requested.Name) = $($requested.Value)"
    }
}

$issuePatch = @{}
if ($AddLabels) { $issuePatch.labels = @( (@($issue.labels | ForEach-Object { $_.name }) + $AddLabels) | Select-Object -Unique ) }
if ($AddAssignees) { $issuePatch.assignees = @( (@($issue.assignees | ForEach-Object { $_.login }) + $AddAssignees) | Select-Object -Unique ) }
if ($PSBoundParameters.ContainsKey('MilestoneNumber') -or $MilestoneTitle) { $issuePatch.milestone = $MilestoneNumber }
if ($State) { $issuePatch.state = $State }
if ($issuePatch.Count -gt 0 -and $PSCmdlet.ShouldProcess("$Repository#$IssueNumber", 'Update issue fields')) {
    $null = Invoke-GitHubRest -Client $client -Method Patch -Path "issues/$IssueNumber" -Body $issuePatch
    Write-Output 'Issue fields updated'
}
if ($ParentIssueNumber) {
    if ($ParentIssueNumber -eq $IssueNumber) { throw 'An issue cannot be its own parent.' }
    if ($PSCmdlet.ShouldProcess("$Repository#$IssueNumber", "Set parent issue #$ParentIssueNumber")) {
        $null = Invoke-GitHubRest -Client $client -Method Post -Path "issues/$ParentIssueNumber/sub_issues" -Body @{ sub_issue_id = $issue.id }
        Write-Output "Parent issue = #$ParentIssueNumber"
    }
}
foreach ($number in $BlockedByIssueNumbers) {
    if ($number -eq $IssueNumber) { throw 'An issue cannot block itself.' }
    $other = Invoke-GitHubRest -Client $client -Method Get -Path "issues/$number"
    if ($PSCmdlet.ShouldProcess("$Repository#$IssueNumber", "Add blocked-by relationship to #$number")) {
        $null = Invoke-GitHubRest -Client $client -Method Post -Path "issues/$IssueNumber/dependencies/blocked_by" -Body @{ issue_id = $other.id }
        Write-Output "Blocked by #$number"
    }
}
foreach ($number in $BlocksIssueNumbers) {
    if ($number -eq $IssueNumber) { throw 'An issue cannot block itself.' }
    if ($PSCmdlet.ShouldProcess("$Repository#$IssueNumber", "Add blocking relationship to #$number")) {
        $null = Invoke-GitHubRest -Client $client -Method Post -Path "issues/$number/dependencies/blocked_by" -Body @{ issue_id = $issue.id }
        Write-Output "Blocks #$number"
    }
}
if ($CreateLinkedBranch) {
    $base = Invoke-GitHubRest -Client $client -Method Get -Path 'git/ref/heads/main'
    $mutation = @'
mutation($issue: ID!, $name: String!, $oid: GitObjectID!) {
  createLinkedBranch(input: { issueId: $issue, name: $name, oid: $oid }) {
    linkedBranch { id }
  }
}
'@
    if ($PSCmdlet.ShouldProcess("$Repository#$IssueNumber", "Create linked branch $CreateLinkedBranch")) {
        $null = Invoke-GitHubGraphQL -Client $client -Query $mutation -Variables @{ issue = $issue.node_id; name = $CreateLinkedBranch; oid = $base.object.sha }
        Write-Output "Linked branch = $CreateLinkedBranch"
    }
}
if ($PullRequestUrl) {
    if ($PullRequestUrl -notmatch '^https://github\.com/[^/]+/[^/]+/pull/\d+$') { throw 'PullRequestUrl must be a GitHub pull request URL.' }
    $Comment = if ($Comment) { "$Comment`n`nPR: $PullRequestUrl" } else { "PR: $PullRequestUrl" }
}
if ($Comment -and $PSCmdlet.ShouldProcess("$Repository#$IssueNumber", 'Post issue comment')) {
    $null = Invoke-GitHubRest -Client $client -Method Post -Path "issues/$IssueNumber/comments" -Body @{ body = $Comment }
    Write-Output 'Issue comment posted'
}
