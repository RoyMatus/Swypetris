<#[
.SYNOPSIS
Updates a Swypetris issue and its GitHub Project fields through the GitHub API.
.EXAMPLE
./tools/Update-Issue.ps1 -IssueNumber 70 -Status 'In Progress' -WorkType Design -Priority Medium
.EXAMPLE
./tools/Update-Issue.ps1 -IssueNumber 70 -Status Testing -Comment 'Verified on API 35.' -WhatIf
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
    [string]$BranchBase,
    [ValidatePattern('^[a-f0-9]{40}\z')][string]$ExpectedBaseSha,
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
$intent = @{}
foreach ($key in 'Status','WorkType','Priority','AddLabels','AddAssignees','MilestoneNumber','MilestoneTitle',
    'ParentIssueNumber','BlockedByIssueNumbers','BlocksIssueNumbers','CreateLinkedBranch','BranchBase','ExpectedBaseSha',
    'State','Comment','PullRequestUrl') {
    if (!$PSBoundParameters.ContainsKey($key)) { continue }
    if ($Inspect) { throw "-Inspect cannot be combined with -$key." }
    $value = $PSBoundParameters[$key]
    if (!$value -or @($value | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count) { throw "Empty -$key." }
    $intent[$key] = $value
}
if ($BranchBase -and !$CreateLinkedBranch) { throw '-BranchBase requires -CreateLinkedBranch.' }
if ($ExpectedBaseSha -and !$BranchBase) { throw '-ExpectedBaseSha requires -BranchBase.' }
if ($BranchBase -and !$ExpectedBaseSha) { throw 'Custom -BranchBase requires -ExpectedBaseSha.' }
if ($MilestoneTitle -and $MilestoneNumber) { throw 'Select a milestone by title or number.' }
if ($PullRequestUrl -and $PullRequestUrl -cnotmatch '^https://github\.com/RoyMatus/Swypetris/pull/[1-9]\d*\z') {
    throw 'Invalid Swypetris PullRequestUrl.'
}
if ($CreateLinkedBranch) {
    if ($CreateLinkedBranch -eq 'main' -or $CreateLinkedBranch.StartsWith('-')) { throw 'Invalid branch.' }
    & git check-ref-format "refs/heads/$CreateLinkedBranch"
    if ($LASTEXITCODE) { throw 'Invalid linked branch name.' }
}
Import-Module (Join-Path $PSScriptRoot 'GitHub-Api.psm1') -Force
$client = New-GitHubClient -Repository $Repository

Import-Module (Join-Path $PSScriptRoot 'harness/IssueGraph.psm1')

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
Import-Module (Join-Path $PSScriptRoot 'harness/IssueOperations.psm1')
$options = @{WhatIf=[bool]$WhatIfPreference}
if ($PSBoundParameters.ContainsKey('Confirm')) { $options.Confirm = $PSBoundParameters.Confirm }
Invoke-IssueOperations -Client $client -Number $IssueNumber -Intent $intent @options
