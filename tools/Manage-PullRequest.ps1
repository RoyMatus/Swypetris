<#
.SYNOPSIS
Creates, inspects, updates, or merges a Swypetris pull request through the GitHub API.
.EXAMPLE
./tools/Manage-PullRequest.ps1 -Action Create -IssueNumber 70 -Head feat/issue-70-launcher-icon -Title 'Launcher icon' -BodyFile .\pr-body.md -WhatIf
.EXAMPLE
./tools/Manage-PullRequest.ps1 -Action Create -Head chore/agent-skills-delegation -Title 'Update agent guidance' -BodyFile .\pr-body.md -WhatIf
.EXAMPLE
./tools/Manage-PullRequest.ps1 -Action Inspect -PullRequestNumber 72
.EXAMPLE
./tools/Manage-PullRequest.ps1 -Action Update -PullRequestNumber 72 -Title 'Updated title' -BodyFile .\pr-body.md -WhatIf
.EXAMPLE
./tools/Manage-PullRequest.ps1 -Action Merge -PullRequestNumber 72 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateSet('Create', 'Inspect', 'Update', 'Merge')][string]$Action,
    [string]$Repository = 'RoyMatus/Swypetris',
    [ValidateRange(1, 1000000)][int]$IssueNumber,
    [string]$Head,
    [string]$Base = 'main',
    [string]$Title,
    [string]$BodyFile,
    [ValidateRange(1, 1000000)][int]$PullRequestNumber,
    [string]$EvidencePath,
    [string]$EpicDeliveryPath,
    [int[]]$KeepOpenIssueNumbers,
    [string]$Python = 'python',
    [switch]$Draft
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'GitHub-Api.psm1') -Force
$client = New-GitHubClient -Repository $Repository

function Get-PullRequestChecks([string]$Sha) {
    $response = Invoke-GitHubRest -Client $client -Method Get -Path "commits/$Sha/check-runs?per_page=100"
    $checks = @($response.check_runs | Where-Object { $_ })
    if ($response.total_count -gt $checks.Count) { throw 'More than 100 check runs exist; refusing to assess an incomplete list.' }
    return $checks
}

function Get-PullRequestStatuses([string]$Sha) {
    $response = Invoke-GitHubRest -Client $client -Method Get -Path "commits/$Sha/status?per_page=100"
    $statuses = @($response.statuses | Where-Object { $_ })
    if ($response.total_count -gt $statuses.Count) { throw 'More than 100 commit statuses exist; refusing to assess an incomplete list.' }
    return $statuses
}

if ($Action -eq 'Create') {
    if (!$Head -or !$Title -or !$BodyFile) {
        throw 'Create requires -Head, -Title, and -BodyFile.'
    }
    if ($Head -eq $Base) { throw 'Head and base branches must differ.' }
    $path = (Resolve-Path -LiteralPath $BodyFile -ErrorAction Stop).Path
    $body = [System.IO.File]::ReadAllText($path).Trim()
    if (!$body) { throw 'BodyFile must contain a pull request description.' }
    if ($IssueNumber) {
        $issue = Invoke-GitHubRest -Client $client -Method Get -Path "issues/$IssueNumber"
        if ($issue.pull_request) { throw "#$IssueNumber is a pull request, not an issue." }
    }
    $null = Invoke-GitHubRest -Client $client -Method Get -Path "git/ref/heads/$Head"
    if ($IssueNumber -and $body -notmatch "(?im)\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s+#$IssueNumber\b") {
        $body = "$body`n`nCloses #$IssueNumber"
    }
    if ($PSCmdlet.ShouldProcess("$Repository $Head -> $Base", 'Create pull request')) {
        $pr = Invoke-GitHubRest -Client $client -Method Post -Path 'pulls' -Body @{ title = $Title; head = $Head; base = $Base; body = $body; draft = $Draft.IsPresent }
        [pscustomobject]@{ Number = $pr.number; Url = $pr.html_url; State = $pr.state; Draft = $pr.draft }
    }
    return
}

if (!$PullRequestNumber) { throw "$Action requires -PullRequestNumber." }
$pr = Invoke-GitHubRest -Client $client -Method Get -Path "pulls/$PullRequestNumber"

if ($Action -eq 'Update') {
    if ($pr.state -ne 'open' -or $pr.merged) { throw "PR #$PullRequestNumber must be open and unmerged to update it." }
    $update = @{}
    if ($PSBoundParameters.ContainsKey('Title')) {
        if ([string]::IsNullOrWhiteSpace($Title)) { throw 'Update -Title cannot be empty.' }
        $update.title = $Title
    }
    if ($PSBoundParameters.ContainsKey('BodyFile')) {
        $path = (Resolve-Path -LiteralPath $BodyFile -ErrorAction Stop).Path
        $body = [System.IO.File]::ReadAllText($path).Trim()
        if (!$body) { throw 'BodyFile must contain a pull request description.' }
        $update.body = $body
    }
    if ($update.Count -eq 0) { throw 'Update requires -Title, -BodyFile, or both.' }
    if ($PSCmdlet.ShouldProcess("$Repository PR #$PullRequestNumber", 'Update pull request')) {
        $null = Invoke-GitHubRest -Client $client -Method Patch -Path "pulls/$PullRequestNumber" -Body $update
        $updated = Invoke-GitHubRest -Client $client -Method Get -Path "pulls/$PullRequestNumber"
        foreach ($field in $update.Keys) {
            if ($updated.$field -cne $update[$field]) { throw "GitHub did not confirm the updated PR $field for #$PullRequestNumber." }
        }
        [pscustomobject]@{ Number = $updated.number; Url = $updated.html_url; State = $updated.state; Title = $updated.title; BodyUpdated = $update.ContainsKey('body') }
    }
    return
}

if ($pr.number -ne $PullRequestNumber) { throw 'Unexpected pull request identity.' }
$checks = @()
$statuses = @()
$requiredChecks = @()
if ($pr.state -eq 'open' -and !$pr.merged) {
    $checks = @(Get-PullRequestChecks $pr.head.sha)
    $statuses = @(Get-PullRequestStatuses $pr.head.sha)
    $requiredChecks = @(Get-GitHubRequiredChecks -Client $client -Branch $pr.base.ref)
}
$localVerified = $false
$route = $null
$localError = 'Local verification evidence is required.'
if ($EvidencePath -and $pr.state -eq 'open' -and !$pr.merged) {
    try {
        Import-Module (Join-Path $PSScriptRoot 'LocalVerification.psm1') -Force
        Import-Module (Join-Path $PSScriptRoot 'harness/EpicDelivery.psm1')
        $project = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
        $baseRef = Invoke-GitHubRest -Client $client -Method Get -Path "git/ref/heads/$($pr.base.ref)"
        $verifiedBase = $baseRef.object.sha
        $route = Get-EpicDeliveryRoute -Client $client -PullRequest $pr -Base $verifiedBase -Project $project -PlanPath $EpicDeliveryPath -Python $Python
        $null = Assert-LocalVerificationEvidence -RequireFull:$route.RequireFull -EvidencePath $EvidencePath -Project $project -HeadSha $pr.head.sha -BaseSha $verifiedBase -PullRequestNumber $PullRequestNumber -Python $Python
        $localVerified = $true
    } catch { $localError = $_.Exception.Message }
}
$blockers = @(Get-GitHubPullRequestBlockers -PullRequest $pr -Checks $checks -Statuses $statuses -RequiredChecks $requiredChecks -LocalVerificationPassed:$localVerified)
if (!$localVerified) { $blockers += $localError }
$checkSummary = @($checks | ForEach-Object { "$($_.name): $($_.status)/$($_.conclusion)" })
$statusSummary = @($statuses | ForEach-Object { "$($_.context): $($_.state)" })
$requiredSummary = @($requiredChecks | ForEach-Object { if ($null -ne $_.app_id) { "$($_.context) (app $($_.app_id))" } else { $_.context } })

if ($Action -eq 'Inspect') {
    [pscustomobject]@{
        Number = $pr.number
        Url = $pr.html_url
        State = $pr.state
        Draft = $pr.draft
        Merged = $pr.merged
        MergeCommitSha = if ($pr.merged) { $pr.merge_commit_sha } else { $null }
        Head = $pr.head.sha
        HeadRef = $pr.head.ref
        BaseRef = $pr.base.ref
        Mergeable = $pr.mergeable
        MergeableState = $pr.mergeable_state
        Checks = $checkSummary
        Statuses = $statusSummary
        RequiredChecks = $requiredSummary
        DeliveryMode = $route.Mode
        ReadyToMerge = ($blockers.Count -eq 0)
        Blockers = $blockers
    }
    return
}

if (!$localVerified) { throw $localError }
Assert-GitHubPullRequestReady -PullRequest $pr -Checks $checks -Statuses $statuses -RequiredChecks $requiredChecks -LocalVerificationPassed
if ($KeepOpenIssueNumbers) { Assert-GitHubIssuesRemainOpen -Client $client -PullRequest $pr -IssueNumbers $KeepOpenIssueNumbers }

if ($PSCmdlet.ShouldProcess("$Repository PR #$PullRequestNumber", 'Merge via squash')) {
    $lease = if ($route.RequireFull) { Enter-EpicCoordinator }
    try {
        $fresh = Invoke-GitHubRest -Client $client -Method Get -Path "pulls/$PullRequestNumber"
        if ($fresh.number -ne $PullRequestNumber -or $fresh.state -ne 'open' -or $fresh.merged -or $fresh.draft -or
            $fresh.head.sha -cne $pr.head.sha -or $fresh.head.ref -cne $pr.head.ref -or $fresh.base.sha -cne $verifiedBase -or
            $fresh.body -cne $pr.body) { throw 'Pull request changed after verification.' }
        $final = Get-EpicDeliveryRoute -Client $client -PullRequest $fresh -Base $verifiedBase -Project $project -PlanPath $EpicDeliveryPath -Python $Python
        if ($final.Identity -cne $route.Identity -or $final.Mode -cne $route.Mode) { throw 'Delivery route changed.' }
        $null = Assert-LocalVerificationEvidence -RequireFull:$final.RequireFull -EvidencePath $EvidencePath -Project $project -HeadSha $pr.head.sha -BaseSha $verifiedBase -PullRequestNumber $PullRequestNumber -Python $Python
        if ($KeepOpenIssueNumbers) { Assert-GitHubIssuesRemainOpen -Client $client -PullRequest $pr -IssueNumbers $KeepOpenIssueNumbers }
        # GitHub's merge endpoint only supports expected HEAD. Read main last.
        $latestBase = Invoke-GitHubRest -Client $client -Method Get -Path "git/ref/heads/$($pr.base.ref)"
        if ($latestBase.object.sha -ne $verifiedBase) { throw 'Base advanced after local verification; update and verify again.' }
        $result = Invoke-GitHubRest -Client $client -Method Put -Path "pulls/$PullRequestNumber/merge" -Body @{ merge_method = 'squash'; sha = $pr.head.sha }
        if ($result.merged -ne $true) { throw "GitHub did not confirm the merge of PR #$PullRequestNumber." }
        [pscustomobject]@{ Number = $PullRequestNumber; Merged = $result.merged; Sha = $result.sha; Message = $result.message }
    } finally {
        if ($lease) { $lease.ReleaseMutex(); $lease.Dispose() }
    }
}
