# Offline integration checks: the copied script imports only the fixture module.
$ErrorActionPreference = 'Stop'
$fixtureRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('project-sync-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $fixtureRoot | Out-Null
Copy-Item (Join-Path $PSScriptRoot '../Sync-IssueProject.ps1') $fixtureRoot
$fixtureModule = @'
function New-GitHubClient { param($Repository) @{ Repository = $Repository } }
function Invoke-GitHubRestPaged { param($Client, $Path) $global:ProjectSyncFixture.Issues }
function Invoke-GitHubRest { param($Client, $Method, $Path) @{ state = 'open' } }
function Invoke-GitHubGraphQL {
    param($Client, $Query, $Variables)
    $state = $global:ProjectSyncFixture
    if ($state.ScopeError) { throw 'INSUFFICIENT_SCOPES' }
    if ($Query -match '^mutation') {
        $state.Writes++
        if ($state.DenyWrite -eq $state.Writes) { throw 'FORBIDDEN' }
        if ($state.FailWrite -eq $state.Writes) { throw 'timeout' }
        if (!$state.IgnoreWrites) {
            if ($Query -match 'updateProjectV2ItemFieldValue') {
                $status = if ($Variables.option -eq 'done') { 'Done' } elseif ($Variables.option -eq 'backlog') { 'Backlog' } else { throw 'Invalid option' }
                ($state.Items | Where-Object id -eq $Variables.item).fieldValues = @{ nodes = @(@{ name = $status; field = @{ name = 'Status' } }) }
            } elseif ($Query -match 'addProjectV2ItemById') {
                $state.Items += [pscustomobject]@{ id = "item-$($Variables.content)"; isArchived = $false; content = @{ id = $Variables.content }; fieldValues = @{ nodes = @() } }
            } elseif ($Query -match 'unarchiveProjectV2Item') {
                ($state.Items | Where-Object id -eq $Variables.item).isArchived = $false
            } else { throw 'Unexpected mutation.' }
        }
        if ($state.LostWrite -eq $state.Writes) { throw 'timeout' }
        return @{}
    }
    if ($Query -notmatch 'archivedStates: \[ARCHIVED, NOT_ARCHIVED\]') { throw 'Archived items were not requested.' }
    $nodes = $state.Items
    $hasNext = $false
    $cursor = $null
    if ($state.Paginated -and !$Variables.after) { $nodes = @(); $hasNext = $true; $cursor = 'page2' }
    if ($state.Paginated -and $Variables.after -ne $null -and $Variables.after -ne 'page2') { throw 'Incorrect cursor.' }
    foreach ($item in $nodes) {
        $item.content.__typename='Issue'
        $item.fieldValues.pageInfo=@{hasNextPage=$false}
    }
    @{ user = @{ login='RoyMatus'; projectV2 = @{ id='PVT_kwHOAPYCks4Bk5rX'; number=7; url='https://github.com/users/RoyMatus/projects/7'; title = 'Fixture';
        fields = @{ nodes = @(@{ id = 'status'; name = 'Status'; options = @(@{ id = 'backlog'; name = 'Backlog' }, @{ id = 'done'; name = 'Done' }) }); pageInfo = @{ hasNextPage = $false } };
        views = @{ nodes = @(@{ number = 2; name = 'Open'; filter = 'is:open' }); pageInfo = @{ hasNextPage = $false } };
        items = @{ nodes = $nodes; pageInfo = @{ hasNextPage = $hasNext; endCursor = $cursor } }
    } } }
}
Export-ModuleMember -Function New-GitHubClient, Invoke-GitHubRest, Invoke-GitHubRestPaged, Invoke-GitHubGraphQL
'@
Set-Content (Join-Path $fixtureRoot 'GitHub-Api.psm1') $fixtureModule
$harness = New-Item -ItemType Directory -Path (Join-Path $fixtureRoot 'harness')
@'
function Get-IssueGraph {
    param($Client,[int[]]$IssueNumbers,[switch]$IncludeContent)
    if (!$IncludeContent) { throw 'Expected a full graph read.' }
    $s = $global:ProjectSyncFixture
    $s.Reads++
    if ($s.ScopeError) { return @{ProjectAccessError='ProjectAccessError: access is unavailable'} }
    if ($s.ChangeAt -eq $s.Reads) { $s.Issues[0].Labels=@('changed') }
    if ($s.MoveBaseAt -eq $s.Reads) { $s.Issues[0].Closing[0].baseRefName='elsewhere' }
    $rows = foreach ($n in $IssueNumbers) {
        $i = $s.Issues | Where-Object number -eq $n
        $items = @($s.Items | Where-Object { $_.content.id -ceq $i.node_id })
        if (!$i -or $items.Count -gt 1) { throw 'Missing issue or duplicate project membership.' }
        $item = $items[0]
        $field = @{id='status';name='Status';options=@(@{id='backlog';name='Backlog'},@{id='done';name='Done'})}
        if ($s.InvalidField -eq $n) { $field.options=@() }
        [pscustomobject]@{
            Number=$n;Repository=$Client.Repository;NodeId=$i.node_id;State=$i.State;StateReason=$i.Reason;Complete=$true
            UpdatedAt='2026-01-01T00:00:00Z';Labels=$i.Labels;ParentIssue=$i.Parent;Children=$i.Children
            ClosingPullRequests=$i.Closing;PullRequests=$i.Referenced
            Project=@{id='PVT_kwHOAPYCks4Bk5rX';number=7;url='https://github.com/users/RoyMatus/projects/7'}
            ProjectItemId=$item.id;ProjectArchived=$item.isArchived;ProjectStatus=$item.fieldValues.nodes?[0]?.name
            Fields=@($field);Views=@();FieldAvailability=@{Project=$true;Status=$true}
        }
    }
    @{Schema=1;Repository=$Client.Repository;Issues=@($rows);Complete=(!$s.Findings.Count)
      Relations=@{Findings=$s.Findings;OutsideScope=@()}}
}
Export-ModuleMember -Function Get-IssueGraph
'@ | Set-Content (Join-Path $harness 'IssueGraph.psm1')
function New-FixtureIssue($Number) {
    [pscustomobject]@{number=$Number;node_id="issue$Number";pull_request=$null;State='open';Reason=$null;Labels=@()
        Parent=$null;Children=@();Closing=@();Referenced=@()}
}
function Set-Delivered($Issue) {
    $Issue.State='closed'
    $Issue.Reason='completed'
    $Issue.Closing=@(@{id='pr';number=33;url='https://github.com/RoyMatus/Swypetris/pull/33';state='MERGED';merged=$true
        mergedAt='2026-01-02T00:00:00Z';mergeCommit=@{oid='a'*40};baseRefName='main';repository=@{nameWithOwner='RoyMatus/Swypetris'}})
}
function Reset-Fixture {
    $global:ProjectSyncFixture = @{
        Issues = @((New-FixtureIssue 1)); Reads=0; Findings=@()
        Items = @(); Writes = 0; IgnoreWrites = $false; ScopeError = $false; Paginated = $false
    }
}
$script:assertions = 0
function Assert-Fixture([bool]$Condition, [string]$Message) {
    if (!$Condition) { throw $Message }
    $script:assertions++
}
function Assert-Rejection([scriptblock]$Command, [string]$Pattern) {
    $message = try { & $Command | Out-Null; '' } catch { $_.Exception.Message }
    Assert-Fixture ($message -match $Pattern) "Expected '$Pattern', got '$message'."
}
try {
    $scriptPath = Join-Path $fixtureRoot 'Sync-IssueProject.ps1'
    Reset-Fixture
    Assert-Rejection { & $scriptPath } 'IssueNumbers'
    Assert-Rejection { & $scriptPath -IssueNumbers 1,1 } 'unique'
    Assert-Rejection { & $scriptPath -IssueNumbers 0 } 'positive'
    Assert-Rejection { & $scriptPath -IssueNumbers 1 -Repository 'Other/Repo' } 'repository'
    Assert-Rejection { & $scriptPath -IssueNumbers 1 -CompletedStatus 'Testing' } 'Backlog and Done'
    Assert-Rejection { & $scriptPath -IssueNumbers 1 -Inspect -OpenStatus Backlog } 'Inspect'
    Assert-Rejection { & $scriptPath -IssueNumbers 1 -Inspect -ReconcileEpic } 'Inspect'
    Assert-Fixture ($global:ProjectSyncFixture.Writes -eq 0) 'Invalid scope was writable.'
    $result = & $scriptPath -Inspect
    Assert-Fixture ($result.MissingIssues -contains 1 -and $global:ProjectSyncFixture.Writes -eq 0) 'Inspect wrote or missed an issue.'
    $result = & $scriptPath -IssueNumbers 1 -WhatIf
    Assert-Fixture ($global:ProjectSyncFixture.Writes -eq 0 -and $result.RemainingIssues -contains 1) 'WhatIf wrote or hid the remaining issue.'
    $result = & $scriptPath -IssueNumbers 1
    Assert-Fixture ($result.RemainingIssues.Count -eq 0 -and $result.RemainingStatusIssues.Count -eq 0 -and $global:ProjectSyncFixture.Writes -eq 2) 'Missing issue or status was not repaired.'
    $result = & $scriptPath -IssueNumbers 1
    Assert-Fixture ($global:ProjectSyncFixture.Writes -eq 2) 'Second run duplicated an existing item.'
    $global:ProjectSyncFixture.Items[0].fieldValues.nodes[0].name = 'Done'
    $result = & $scriptPath -Inspect
    Assert-Fixture ($result.StaleCompletedIssues -contains 1 -and $global:ProjectSyncFixture.Writes -eq 2) 'Inspect did not report a stale completed status.'
    $result = & $scriptPath -IssueNumbers 1
    Assert-Fixture ($result.RemainingStatusIssues.Count -eq 0 -and $global:ProjectSyncFixture.Items[0].fieldValues.nodes[0].name -eq 'Backlog') 'Reopened issue retained Done.'
    $global:ProjectSyncFixture.Items[0].fieldValues.nodes[0].name = 'In Progress'
    $result = & $scriptPath -IssueNumbers 1
    Assert-Fixture ($global:ProjectSyncFixture.Items[0].fieldValues.nodes[0].name -eq 'In Progress') 'An active status was overwritten.'
    $global:ProjectSyncFixture.Items[0].isArchived = $true
    $result = & $scriptPath -IssueNumbers 1
    Assert-Fixture ($result.ArchivedOpenIssues -contains 1 -and !$global:ProjectSyncFixture.Items[0].isArchived) 'Archived issue was not restored.'
    $global:ProjectSyncFixture.Paginated = $true
    $result = & $scriptPath -Inspect
    Assert-Fixture ($result.MissingIssues.Count -eq 0) 'Project pagination lost an item.'
    $global:ProjectSyncFixture.Issues += [pscustomobject]@{ number = 2; node_id = 'pr2'; pull_request = @{} }
    $result = & $scriptPath -Inspect
    Assert-Fixture ($result.OpenIssueCount -eq 1) 'A pull request was counted as an issue.'
    Reset-Fixture
    $global:ProjectSyncFixture.IgnoreWrites = $true
    $message = try { & $scriptPath -IssueNumbers 1 | Out-Null; '' } catch { $_.Exception.Message }
    Assert-Fixture ($message -match 'not confirmed') 'An unconfirmed write was accepted.'
    Reset-Fixture
    $global:ProjectSyncFixture.ScopeError = $true
    $message = try { & $scriptPath -IssueNumbers 1 | Out-Null; '' } catch { $_.Exception.Message }
    Assert-Fixture ($message -match 'access is unavailable' -and $global:ProjectSyncFixture.Writes -eq 0) 'Permission failure was not surfaced.'
    '12 project synchronization checks passed.'
    foreach ($fault in 'field','self-parent','cycle','missing-link','foreign','unmerged','wrong-base','reason') {
        Reset-Fixture
        $s=$global:ProjectSyncFixture
        $other=New-FixtureIssue 2
        $s.Issues += $other
        Set-Delivered $other
        switch ($fault) {
            'field' { $s.InvalidField=2 }
            'self-parent' { $s.Findings=@(@{Code='SELF_LINK'}) }
            'cycle' { $s.Findings=@(@{Code='DEPENDENCY_CYCLE'}) }
            'missing-link' { $other.Referenced=$other.Closing; $other.Closing=@() }
            'foreign' { $other.Closing[0].repository.nameWithOwner='Other/Repo' }
            'unmerged' { $other.Closing[0].merged=$false }
            'wrong-base' { $other.Closing[0].baseRefName='other' }
            'reason' { $other.Reason=$null }
        }
        Assert-Rejection { & $scriptPath -IssueNumbers 1,2 } 'field|relation|delivery|closure'
        Assert-Fixture ($s.Writes -eq 0) "Invalid $fault was detected after a write."
    }
    Reset-Fixture
    $s=$global:ProjectSyncFixture
    $s.Issues += New-FixtureIssue 2
    $s.LostWrite=1
    $null = & $scriptPath -IssueNumbers 1
    Assert-Fixture ($s.Writes -eq 2 -and $s.Items.Count -eq 1 -and $s.Items[0].content.id -eq 'issue1') 'Lost response duplicated a write or exceeded scope.'
    $s.Items[0].fieldValues.nodes[0].name='On Hold'
    $s.Issues[1].State='closed'
    $s.Issues[1].Reason='not_planned'
    $null = & $scriptPath -IssueNumbers 1,2
    Assert-Fixture ($s.Writes -eq 2) 'Held or cancelled issue was changed.'
    $s.Items[0].fieldValues.nodes[0].name='Testing'
    Set-Delivered $s.Issues[0]
    $null = & $scriptPath -IssueNumbers 1
    $null = & $scriptPath -IssueNumbers 1
    Assert-Fixture ($s.Writes -eq 3 -and $s.Items[0].fieldValues.nodes[0].name -eq 'Done') 'Delivery reconciliation was not idempotent.'
    Reset-Fixture
    $s=$global:ProjectSyncFixture
    $s.FailWrite=2
    Assert-Rejection { & $scriptPath -IssueNumbers 1 } 'confirmed.*#1'
    $null = & $scriptPath -IssueNumbers 1
    Assert-Fixture ($s.Writes -eq 3 -and $s.Items.Count -eq 1) 'Partial progress caused duplicate membership.'
    Reset-Fixture
    $s=$global:ProjectSyncFixture
    $s.DenyWrite=1
    Assert-Rejection { & $scriptPath -IssueNumbers 1 } 'ProjectAccessError'
    Assert-Fixture ($s.Writes -eq 1 -and $s.Reads -eq 2) 'Continued after access loss.'
    Reset-Fixture
    $s=$global:ProjectSyncFixture
    $s.ChangeAt=2
    Assert-Rejection { & $scriptPath -IssueNumbers 1 } 'changed'
    Assert-Fixture ($s.Writes -eq 0) 'Overwrote concurrent edits.'
    Reset-Fixture
    $s=$global:ProjectSyncFixture
    Set-Delivered $s.Issues[0]
    $s.MoveBaseAt=2
    Assert-Rejection { & $scriptPath -IssueNumbers 1 } 'delivery'
    Assert-Fixture ($s.Writes -eq 0) 'Accepted moved base after the initial plan.'
    Reset-Fixture
    $s=$global:ProjectSyncFixture
    $s.Issues += New-FixtureIssue 2
    $null = & $scriptPath -IssueNumbers 1
    $s.Issues[0].State='closed'
    $s.Issues[0].Reason='completed'
    $s.Issues[0].Children=@(2)
    $s.Issues[1].Parent=1
    Assert-Rejection { & $scriptPath -IssueNumbers 1 } 'ReconcileEpic'
    Assert-Rejection { & $scriptPath -IssueNumbers 1 -ReconcileEpic } 'delivery'
    Assert-Fixture ($s.Writes -eq 2) 'Epic inferred delivery from order.'
    Set-Delivered $s.Issues[1]
    $null = & $scriptPath -IssueNumbers 1 -ReconcileEpic
    Assert-Fixture ($s.Writes -eq 3 -and $s.Items.Count -eq 1 -and $s.Items[0].fieldValues.nodes[0].name -eq 'Done') 'Epic write expanded to its children.'
    "$script:assertions total project synchronization assertions passed."
} finally {
    Get-Module -All | Where-Object { $_.Path -and $_.Path.StartsWith($fixtureRoot,[StringComparison]::OrdinalIgnoreCase) } | Remove-Module -Force
    Remove-Variable ProjectSyncFixture -Scope Global -ErrorAction SilentlyContinue
    # Verify the exact temporary directory before deleting fixture files.
    $resolved = [System.IO.Path]::GetFullPath($fixtureRoot)
    $tempRoot = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
    if (!$resolved.StartsWith($tempRoot, [System.StringComparison]::OrdinalIgnoreCase)) { throw 'Fixture cleanup escaped the temporary directory.' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
