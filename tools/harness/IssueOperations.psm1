# Fresh inputs are read separately so Get-IssueOperationPlan never needs a client.
Import-Module (Join-Path $PSScriptRoot '../GitHub-Api.psm1')
Import-Module (Join-Path $PSScriptRoot 'IssueGraph.psm1')
Import-Module (Join-Path $PSScriptRoot 'IssueLinks.psm1')

function Get-CustomBranchBaseIdentity {
    param([hashtable]$Intent, $Issue, $ParentIssue)
    if (!$Intent.BranchBase) {
        if ($Intent.ExpectedBaseSha) { throw '-ExpectedBaseSha requires -BranchBase.' }
        return $null
    }
    $branch = [string]$Intent.BranchBase
    $match = [regex]::Match($branch, '^codex/epic-([1-9]\d*)-integration\z')
    $parentNumber = 0
    if (!$Intent.CreateLinkedBranch -or !$Intent.ExpectedBaseSha -or !$match.Success -or
        ![int]::TryParse($match.Groups[1].Value, [ref]$parentNumber) -or $parentNumber -gt 1000000 -or
        $parentNumber -eq 345 -or $Issue.ParentIssue -ne $parentNumber -or
        [string]$Intent.ExpectedBaseSha -cnotmatch '^[a-f0-9]{40}\z') {
        throw 'Invalid -BranchBase, native parent, or -ExpectedBaseSha; epic #345 is excluded.'
    }
    if ($null -ne $ParentIssue) {
        if (!$ParentIssue.Complete -or $ParentIssue.Repository -cne 'RoyMatus/Swypetris' -or
            $ParentIssue.Number -ne $parentNumber -or !$ParentIssue.NodeId) {
            throw 'Custom branch base parent issue is missing or foreign.'
        }
        $linked = @($ParentIssue.BranchRecords | Where-Object { $_.ref.name -ceq $branch })
        if ($linked.Count -ne 1 -or $linked[0].ref.target.oid -cnotmatch '^[a-f0-9]{40}\z' -or
            $linked[0].ref.target.oid -cne $Intent.ExpectedBaseSha) {
            throw 'Native parent linked branch is missing, ambiguous, or stale from -ExpectedBaseSha.'
        }
    }
    [pscustomobject]@{ Branch=$branch; ParentIssueNumber=$parentNumber; ExpectedSha=[string]$Intent.ExpectedBaseSha }
}

function Read-IssueOperationInput($Client, [int]$Number, [hashtable]$Intent) {
    # Property extraction in the read-only graph uses ForEach-Object, which honors WhatIf.
    $WhatIfPreference = $false
    $project = $Intent.Status -or $Intent.Priority -or $Intent.WorkType -or $Intent.State -or $Intent.CreateLinkedBranch
    $graph = Get-IssueGraph -Client $Client -IssueNumbers $Number -IncludeContent -SkipProject:(!$project)
    if ($graph.ProjectAccessError) { throw $graph.ProjectAccessError }
    $row = $graph.Issues[0]
    if (!$row.Complete -or $graph.Relations.Findings.Count) { throw 'Incomplete or inconsistent issue facts.' }

    $inputData = @{Issue=$row; Links=@($row)}
    $branchBase = $null
    if ($Intent.BranchBase) {
        $branchBase = Get-CustomBranchBaseIdentity -Intent $Intent -Issue $row
        $parentGraph = Get-IssueGraph -Client $Client -IssueNumbers $branchBase.ParentIssueNumber -SkipProject
        $parentIssue = $parentGraph.Issues[0]
        if ($parentGraph.Issues.Count -ne 1 -or !$parentIssue.Complete -or $parentIssue.ReadError) {
            throw 'Custom branch base parent issue could not be verified.'
        }
        $branchBase = Get-CustomBranchBaseIdentity -Intent $Intent -Issue $row -ParentIssue $parentIssue
        $inputData.ParentIssue = $parentIssue
    }
    if ($Intent.ParentIssueNumber -or $Intent.BlockedByIssueNumbers -or $Intent.BlocksIssueNumbers) {
        # Expand only for relationship validation. The write scope never expands.
        $ids = @($Number) + @($Intent.ParentIssueNumber) + @($Intent.BlockedByIssueNumbers) + @($Intent.BlocksIssueNumbers)
        $ids = @($ids | Where-Object { $null -ne $_ } | Sort-Object -Unique)
        do {
            $links = Get-IssueGraph -Client $Client -IssueNumbers $ids -SkipProject
            if ($links.Relations.Findings.Count -or @($links.Issues | Where-Object { !$_.Complete }).Count) {
                throw 'Incomplete or inconsistent relationship inputs.'
            }
            $ids += @($links.Relations.OutsideScope)
        } while ($links.Relations.OutsideScope.Count)
        $inputData.Links = $links.Issues
    }
    if ($Intent.AddLabels) { $inputData.Labels = @(Invoke-GitHubRestPaged $Client 'labels' | ForEach-Object name) }
    if ($Intent.AddAssignees) { $inputData.Assignees = @(Invoke-GitHubRestPaged $Client 'assignees' | ForEach-Object login) }
    if ($Intent.MilestoneTitle -or $Intent.MilestoneNumber) {
        $inputData.Milestones = @(Invoke-GitHubRestPaged $Client 'milestones?state=all')
    }
    if ($Intent.CreateLinkedBranch) {
        $baseBranch = if ($branchBase) { $branchBase.Branch } else { 'main' }
        $baseResponse = Invoke-GitHubRest $Client Get "git/ref/heads/$baseBranch"
        if ($branchBase) {
            if ($baseResponse.ref -cne "refs/heads/$baseBranch" -or $baseResponse.object.sha -cnotmatch '^[a-f0-9]{40}\z') {
                throw 'Custom branch base ref is missing or has an invalid identity.'
            }
            if ($baseResponse.object.sha -cne $branchBase.ExpectedSha) {
                throw 'Custom branch base SHA is stale or moved from -ExpectedBaseSha.'
            }
        }
        $inputData.Base = $baseResponse.object.sha
        if ($Intent.CreateLinkedBranch -cnotin $row.LinkedBranches) {
            $query = 'query($ref:String!) { repository(owner:"RoyMatus", name:"Swypetris") { nameWithOwner ref(qualifiedName:$ref) { id } } }'
            $repo = (Invoke-GitHubGraphQL $Client $query @{ref="refs/heads/$($Intent.CreateLinkedBranch)"}).repository
            if ($repo.nameWithOwner -cne $Client.Repository -or $repo.ref) { throw 'Unlinked branch collision or foreign repository.' }
        }
    }
    $inputData
}

function Get-DeliveryPullRequest($Issue, $Url) {
    $matchesPr = @($Issue.ClosingPullRequests | Where-Object {
        $_.repository.nameWithOwner -ceq 'RoyMatus/Swypetris' -and $_.number -gt 0 -and
        $_.url -ceq "https://github.com/RoyMatus/Swypetris/pull/$($_.number)" -and (!$Url -or $_.url -ceq $Url) -and
        $_.state -ceq 'MERGED' -and $_.merged -eq $true -and $_.mergedAt -and $_.baseRefName -ceq 'main' -and
        $_.mergeCommit.oid -cmatch '^[0-9a-f]{40}\z' -and $_.headRefOid -cmatch '^[0-9a-f]{40}\z'
    })
    if ($matchesPr.Count -ne 1) { throw 'Expected one native merged closing PR for this issue on main.' }
    $matchesPr[0]
}

function New-IssueStep($Kind, $Path, [hashtable]$Body, $Previous) {
    # Never include comment content or credentials in progress output.
    $key = @($Kind,$Path,$Previous) + @(foreach ($name in ($Body.Keys | Sort-Object)) { $name; $Body[$name] })
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $key -Compress -Depth 5))
    [pscustomobject]@{Kind=$Kind;Path=$Path;Body=$Body;Id=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))}
}

function Get-ProjectStep($Issue, $Name, $Value, $Previous) {
    if (!$Value) { return }
    if (!$Issue.ProjectItemId -or $Issue.ProjectArchived -or $Issue.Project.id -cne 'PVT_kwHOAPYCks4Bk5rX' -or
        $Issue.Project.number -ne 7) { throw 'Expected one active card in the verified project.' }
    $fields = @($Issue.Fields | Where-Object name -ceq $Name)
    $options = @($fields.options | Where-Object name -ceq $Value)
    if ($fields.Count -ne 1 -or !$fields[0].id -or $options.Count -ne 1 -or !$options[0].id) {
        throw "Invalid project field or option for $Name."
    }
    if ($Previous -cne $Value) {
        New-IssueStep Field "$Name = $Value" @{
            project=$Issue.Project.id;item=$Issue.ProjectItemId;field=$fields[0].id;option=$options[0].id
        } $Previous
    }
}

function Get-IssueCommentStep($Issue, $Intent) {
    $reference = $null
    $text = ([string]$Intent.Comment).Replace([string][char]13,'').Trim()
    if ($Intent.PullRequestUrl) {
        $reference = "PR: $($Intent.PullRequestUrl)"
        $text = (@($text,$reference) | Where-Object { $_ }) -join "`n`n"
    }
    if (!$text) { return }
    $same = 0
    foreach ($entry in $Issue.Comments) {
        $body = $entry.Body.Replace([string][char]13,'').Trim()
        if ($body -ceq $text) { $same++ }
        elseif ($reference -and $reference -cin $body.Split([char]10)) { throw 'Completion comment conflict. Review the existing evidence.' }
    }
    if ($same -gt 1) { throw 'Duplicate comment conflict.' }
    if (!$same) { New-IssueStep Comment "issues/$($Issue.Number)/comments" @{body=$text} }
}

function Get-IssueOperationPlan {
    param([int]$Number,[hashtable]$Intent,[hashtable]$Facts)

    $row = $Facts.Issue
    if (!$row.Complete -or $row.Repository -cne 'RoyMatus/Swypetris' -or !$row.NodeId -or $row.Number -ne $Number) {
        throw 'Missing or foreign issue.'
    }
    $parentFacts = if ($Facts.ContainsKey('ParentIssue')) { $Facts.ParentIssue } else { $null }
    if ($Intent.BranchBase -and $null -eq $parentFacts) { throw 'Custom branch base parent link was not loaded.' }
    $branchBase = Get-CustomBranchBaseIdentity -Intent $Intent -Issue $row -ParentIssue $parentFacts
    if ($branchBase -and $Facts.Base -cne $branchBase.ExpectedSha) { throw 'Custom branch base SHA is stale or moved.' }
    if ($row.StateReason -eq 'not_planned') { throw 'Preserve cancellation.' }
    if ($row.ProjectStatus -eq 'On Hold' -and ($Intent.State -or $Intent.CreateLinkedBranch)) { throw 'Preserve explicit On Hold.' }
    if ($row.Children.Count -and ($Intent.State -eq 'closed' -or $Intent.Status -eq 'Done')) {
        throw 'Reconcile epic delivery separately after verifying every child.'
    }
    if ($Intent.State -eq 'closed' -and !$Intent.PullRequestUrl) { throw 'Closing requires -PullRequestUrl.' }
    $pr = $null
    $delivery = $Intent.PullRequestUrl -or $Intent.Status -eq 'Done'
    if ($delivery) {
        $pr = Get-DeliveryPullRequest $row $Intent.PullRequestUrl
        if ($row.State -eq 'closed' -and $row.StateReason -cne 'completed') { throw 'Wrong closure reason.' }
        if ($row.State -ne 'closed' -and $Intent.State -ne 'closed') { throw 'Completion requires confirmed delivery.' }
        if ($Intent.State -eq 'open' -or $Intent.CreateLinkedBranch -or ($Intent.Status -and $Intent.Status -cne 'Done')) {
            throw 'Contradictory completion request.'
        }
    }
    if ($Intent.Status -and $Intent.Status -cne $row.ProjectStatus) {
        if ($row.ProjectStatus -eq 'On Hold') { throw 'Preserve explicit On Hold.' }
        if ($Intent.Status -cne 'Done' -and $row.State -ne 'open') { throw 'Only open issues can be scheduled.' }
        if ($Intent.Status -eq 'Testing' -and $row.ProjectStatus -ne 'In Progress') { throw 'Start work before testing.' }
    }
    $path = "issues/$Number"
    $steps = @(
        if ($Intent.ParentIssueNumber -or $Intent.BlockedByIssueNumbers -or $Intent.BlocksIssueNumbers) {
            $linkIntent = @{}
            foreach ($name in 'ParentIssueNumber','BlockedByIssueNumbers','BlocksIssueNumbers') {
                if ($Intent.ContainsKey($name)) { $linkIntent[$name]=$Intent[$name] }
            }
            foreach ($link in (Get-IssueLinkPlan -Issues $Facts.Links -IssueNumber $Number -Intent $linkIntent)) {
                New-IssueStep $link.Kind $link.Path $link.Body
            }
        }
        foreach ($field in 'Labels','Assignees') {
            $wanted = @($Intent["Add$field"] | Where-Object { $null -ne $_ } | Sort-Object -Unique)
            if (!$wanted.Count) { continue }
            if (@($wanted | Where-Object { $_ -notin $Facts[$field] }).Count) { throw "Unknown $field." }
            $missing = @($wanted | Where-Object { $_ -notin $row.$field })
            if ($missing.Count) {
                $key = $field.ToLowerInvariant()
                New-IssueStep $field "$path/$key" @{$key=$missing}
            }
        }
        if ($Intent.MilestoneNumber -or $Intent.MilestoneTitle) {
            $milestones = @($Facts.Milestones | Where-Object {
                if ($Intent.MilestoneNumber) { $_.number -eq $Intent.MilestoneNumber } else { $_.title -ceq $Intent.MilestoneTitle }
            })
            if ($milestones.Count -ne 1) { throw 'Expected one existing milestone.' }
            if ($row.MilestoneNumber -ne $milestones[0].number) {
                New-IssueStep Milestone $path @{milestone=$milestones[0].number} $row.MilestoneNumber
            }
        }
        if ($Intent.CreateLinkedBranch) {
            if ($row.State -ne 'open') { throw 'Cannot start a closed issue.' }
            if ($Intent.CreateLinkedBranch -cnotin $row.LinkedBranches) {
                if ($Facts.Base -cnotmatch '^[a-f0-9]{40}\z') { throw 'Missing branch base SHA.' }
                New-IssueStep Branch $Intent.CreateLinkedBranch @{issue=$row.NodeId;name=$Intent.CreateLinkedBranch;oid=$Facts.Base}
            }
        }
        Get-ProjectStep $row 'Work Type' $Intent.WorkType $row.ProjectWorkType
        Get-ProjectStep $row Priority $Intent.Priority $row.ProjectPriority
        if ($Intent.State -and $Intent.State -ne $row.State) {
            $patch = @{state=$Intent.State.ToLowerInvariant()}
            if ($Intent.State -eq 'closed') { $patch.state_reason='completed' }
            New-IssueStep State $path $patch $row.State
        }
        Get-IssueCommentStep $row $Intent
        Get-ProjectStep $row Status $Intent.Status $row.ProjectStatus
    )
    [pscustomobject]@{Target=$row.NodeId;Delivery=$pr.mergeCommit.oid;Steps=$steps}
}

function Write-IssueStep($Client, $Step) {
    if ($Step.Kind -eq 'Field') {
        $query = @'
mutation($project:ID!, $item:ID!, $field:ID!, $option:String!) {
  updateProjectV2ItemFieldValue(input:{projectId:$project,itemId:$item,fieldId:$field,
    value:{singleSelectOptionId:$option}}) { projectV2Item { id } }
}
'@
        try { $null = Invoke-GitHubGraphQL $Client $query $Step.Body }
        catch {
            if ($_.Exception.Message -match 'INSUFFICIENT_SCOPES|FORBIDDEN|ProjectAccessError') {
                $Client | Add-Member -NotePropertyName ProjectAccessError -NotePropertyValue 'ProjectAccessError: write denied.' -Force
                throw $Client.ProjectAccessError
            }
            throw
        }
    } elseif ($Step.Kind -eq 'Branch') {
        $query = @'
mutation($issue:ID!, $name:String!, $oid:GitObjectID!) {
  createLinkedBranch(input:{issueId:$issue,name:$name,oid:$oid}) { linkedBranch { id } }
}
'@
        $null = Invoke-GitHubGraphQL $Client $query $Step.Body
    } else {
        $method = if ($Step.Kind -in 'State','Milestone') { 'Patch' } else { 'Post' }
        $null = Invoke-GitHubRest $Client $method $Step.Path $Step.Body
    }
}

function Invoke-IssueOperations {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)]$Client, [int]$Number, [hashtable]$Intent)

    $initial = Get-IssueOperationPlan $Number $Intent (Read-IssueOperationInput $Client $Number $Intent)
    $pending = [Collections.Generic.List[string]]::new()
    foreach ($step in $initial.Steps) { $pending.Add($step.Id) }
    $confirmed = 0
    foreach ($step in $initial.Steps) {
        if (!$PSCmdlet.ShouldProcess("$($Client.Repository)#$Number", "$($step.Kind) $($step.Path) [$($step.Id)]")) {
            if ($WhatIfPreference) { continue }
            break
        }
        $fresh = Get-IssueOperationPlan $Number $Intent (Read-IssueOperationInput $Client $Number $Intent)
        if ($fresh.Target -cne $initial.Target -or $fresh.Delivery -cne $initial.Delivery -or
            ($fresh.Steps.Id -join ',') -cne ($pending -join ',')) {
            throw "Issue preconditions changed after $confirmed confirmed operations. Preview again."
        }
        $uncertain = $false
        try { Write-IssueStep $Client $step }
        catch {
            if ($_.Exception.Message -like 'ProjectAccessError:*') { throw }
            $uncertain = $true
        }
        # A timeout may be a committed write. Never resend without reconciling.
        $facts = Read-IssueOperationInput $Client $Number $Intent
        $after = Get-IssueOperationPlan $Number $Intent $facts
        $pending.RemoveAt(0)
        if ($after.Target -cne $initial.Target -or $after.Delivery -cne $initial.Delivery -or
            ($after.Steps.Id -join ',') -cne ($pending -join ',')) {
            throw "Operation $($step.Id) unconfirmed after $confirmed confirmed operations. Reinspect before retry."
        }
        if ($step.Kind -eq 'Branch') {
            $refs = @($facts.Issue.BranchRecords | Where-Object { $_.ref.name -ceq $step.Body.name })
            if ($refs.Count -ne 1 -or $refs[0].ref.target.oid -cne $step.Body.oid) { throw 'Linked branch SHA unconfirmed.' }
        }
        $confirmed++
        [pscustomobject]@{Issue=$Number;Operation=$step.Kind;Id=$step.Id;Confirmed=$true;Recovered=$uncertain}
    }
}
Export-ModuleMember -Function Get-IssueOperationPlan, Invoke-IssueOperations
