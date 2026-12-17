Import-Module (Join-Path $PSScriptRoot '../GitHub-Api.psm1')
Import-Module (Join-Path $PSScriptRoot '../Verification.psm1')
Import-Module (Join-Path $PSScriptRoot 'IssueGraph.psm1')
Import-Module (Join-Path $PSScriptRoot 'EpicContributions.psm1')

function Read-EpicPolicy($Project,$Base) {
    if ($Base -cnotmatch '^[a-f0-9]{40}\z') { throw 'Invalid delivery base.' }
    # Only a previously reviewed opt-in on the verified main commit can enable integration.
    $path = 'publishing/epic-delivery.json'
    if (!(Invoke-CheckedGit $Project @('ls-tree','--name-only',$Base,'--',$path))) { return }
    $policy = Invoke-CheckedGit $Project @('show',"${Base}:$path") | ConvertFrom-Json -Depth 6 -ErrorAction Stop
    if ($policy.schema -ne 1 -or $policy.mode -cne 'Integrated' -or $policy.owner -cne 'RoyMatus' -or
        $policy.epic -isnot [long] -or $policy.epic -le 0 -or $policy.epic -eq 345 -or $policy.branch -cne "codex/epic-$($policy.epic)-integration" -or
        $policy.required -isnot [array] -or !$policy.required.Count -or $policy.required.Count -gt 100 -or
        @($policy.required | Sort-Object -Unique).Count -ne $policy.required.Count -or
        @($policy.required | Where-Object { $_ -isnot [long] -or $_ -le 0 -or $_ -eq $policy.epic -or $_ -in (345..359) }).Count) {
        throw 'Invalid or unsupported main integration policy.'
    }
    $policy
}

function Test-DeliveryLink($Client,$Issue,$Branch,$Sha,$PrNumber,$HeadRef) {
    if (!$Branch -or !$Sha) { return $false }
    $linked = @($Issue.BranchRecords | Where-Object { $_.ref.name -ceq $Branch })
    if ($linked.Count) { return $linked.Count -eq 1 -and $linked[0].ref.target.oid -ceq $Sha }
    # GitHub can replace a linked branch with a PR. Require the exact native
    # PR relationship AND the still-live branch, never just a matching SHA.
    if (!$PrNumber -or @($Issue.PullRequests | Where-Object {
        $_.repository.nameWithOwner -ceq $Client.Repository -and $_.number -eq $PrNumber -and $_.headRefOid -ceq $Sha
    }).Count -ne 1) { return $false }
    if (!$HeadRef) {
        $query = 'query($ref:String!) { repository(owner:"RoyMatus", name:"Swypetris") { nameWithOwner ref(qualifiedName:$ref) { name target { oid } } } }'
        $repo = (Invoke-GitHubGraphQL $Client $query @{ref="refs/heads/$Branch"}).repository
        if ($repo.nameWithOwner -cne $Client.Repository) { return $false }
        $HeadRef = $repo.ref
    }
    return $HeadRef.name -ceq $Branch -and $HeadRef.target.oid -ceq $Sha
}

function Get-EpicDeliveryRoute {
    [CmdletBinding()]
    param($Client,$PullRequest,[string]$Base,[string]$Project,[string]$PlanPath,[string]$Python='python')
    $WhatIfPreference = $false
    $pr = $PullRequest
    $repo = 'RoyMatus/Swypetris'
    if ($Client.Repository -cne $repo -or $pr.base.repo.full_name -cne $repo -or $pr.base.ref -cne 'main' -or
        $pr.base.sha -cne $Base -or $pr.head.sha -cnotmatch '^[a-f0-9]{40}\z') { throw 'Unexpected PR base or head.' }
    $query = @'
query($number:Int!) {
  viewer { login }
  repository(owner:"RoyMatus", name:"Swypetris") {
    nameWithOwner
    pullRequest(number:$number) {
      number headRefName headRefOid headRef { name target { oid } } baseRefName baseRefOid
      closingIssuesReferences(first:100) {
        nodes { number repository { nameWithOwner } parent { number } }
        pageInfo { hasNextPage }
      }
    }
  }
}
'@
    $live = Invoke-GitHubGraphQL $Client $query @{number=[int]$pr.number}
    $current = $live.repository.pullRequest
    $closing = $current.closingIssuesReferences
    if ($live.repository.nameWithOwner -cne $repo -or $current.number -ne $pr.number -or
        $current.headRefName -cne $pr.head.ref -or $current.headRefOid -cne $pr.head.sha -or
        $current.baseRefName -cne 'main' -or $current.baseRefOid -cne $Base -or
        $closing.pageInfo.hasNextPage -isnot [bool] -or $closing.pageInfo.hasNextPage -or $null -eq $closing.nodes -or
        @($closing.nodes | Where-Object { !$_.number -or $_.repository.nameWithOwner -cne $repo }).Count) {
        throw 'Stale or incomplete PR identity and closing references.'
    }
    $numbers = @($closing.nodes | ForEach-Object { $_.number })
    # Text can flag an incomplete native read. It can never authorize delivery.
    $pattern = '(?im)\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s+(?:RoyMatus/Swypetris)?#(\d+)\b'
    foreach ($match in [regex]::Matches([string]$pr.body,$pattern)) {
        if ([int]$match.Groups[1].Value -notin $numbers) { throw 'Closing reference is missing from native links.' }
    }
    $policy = Read-EpicPolicy $Project $Base
    $reserved = $pr.head.ref -match '^codex/epic-\d+-integration' -or $pr.body -match '<!--\s*swypetris-integrated-epic'
    $registered = $policy -and ($pr.head.ref -ceq $policy.branch -or @($closing.nodes | Where-Object {
        $_.number -in $policy.required -or $_.parent.number -eq $policy.epic
    }).Count)
    $identity = "$($pr.head.ref)/$($pr.head.sha)/$Base/" + (($numbers | Sort-Object) -join ',')
    if (!$PlanPath -and !$reserved -and !$registered -and $numbers.Count -le 1) {
        return [pscustomobject]@{Mode='Sequential'; RequireFull=$false; Identity=$identity}
    }
    if (!$policy -or !$PlanPath -or $pr.head.ref -cne $policy.branch -or $pr.head.repo.full_name -cne $repo -or
        $live.viewer.login -cne $policy.owner -or $pr.user.login -cne $policy.owner) {
        throw 'Combined delivery requires the registered integration branch, coordinator and contribution record.'
    }
    $required = $policy.required
    if ($numbers.Count -ne $required.Count -or (Compare-Object $required $numbers)) { throw 'Closing set changed.' }
    $raw = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $PlanPath -ErrorAction Stop).Path)
    $mapping = [Text.UTF8Encoding]::new($false,$true).GetString($raw).TrimStart([char]0xfeff) | ConvertFrom-Json -Depth 8 -ErrorAction Stop
    if ($mapping.schema -ne 1 -or $mapping.owner -cne $policy.owner -or $mapping.epic -ne $policy.epic -or
        $mapping.pullRequest -ne $pr.number -or $mapping.branch -cne $policy.branch -or $mapping.base -cne $Base -or
        $mapping.head -cne $pr.head.sha -or $mapping.contributions.Count -ne $required.Count -or
        ($mapping.contributions.issue -join ',') -cne ($required -join ',')) { throw 'Stale or incomplete contribution mapping.' }
    $graph = Get-IssueGraph -Client $Client -IssueNumbers (@($policy.epic)+$required)
    if ($graph.ProjectAccessError) { throw $graph.ProjectAccessError }
    $epic = $graph.Issues[0]
    if (!$graph.Complete -or $graph.Issues.Count -ne 1+$required.Count -or $epic.Number -ne $policy.epic -or
        $epic.State -ne 'open' -or $epic.ProjectStatus -ne 'Testing' -or $epic.ProjectArchived -or
        ($epic.Children -join ',') -cne ($required -join ',') -or
        $current.headRef.name -cne $policy.branch -or $current.headRef.target.oid -cne $pr.head.sha -or
        !(Test-DeliveryLink $Client $epic $policy.branch $pr.head.sha $pr.number $current.headRef)) {
        throw 'Integration identity or native epic scope changed.'
    }
    for ($i=0; $i -lt $required.Count; $i++) {
        $child = $graph.Issues[$i+1]
        $number = $required[$i]
        $part = $mapping.contributions[$i]
        if (!$child.Complete -or $child.Number -ne $number -or $child.ParentIssue -ne $policy.epic -or
            $child.State -ne 'open' -or $child.StateReason -eq 'not_planned' -or
            $child.ProjectArchived -or !$child.ProjectItemId -or $child.ProjectStatus -ne 'Testing' -or
            $pr.body -notmatch "(?im)^\s*Closes #$number\s*$" -or
            @($child.ClosingPullRequests | Where-Object { $_.number -eq $pr.number -and $_.repository.nameWithOwner -ceq $repo }).Count -ne 1 -or
            !(Test-DeliveryLink $Client $child $part.branch $part.tested $part.pullRequestNumber)) {
            throw "Requeue issue #$number and verify its links, testing status and affected checks."
        }
    }
    Assert-EpicContributions -Project $Project -Base $Base -Head $pr.head.sha -Contributions $mapping.contributions -Python $Python
    [pscustomobject]@{Mode='Integrated'; RequireFull=$true; Epic=$policy.epic; Required=$required
        Identity=($identity + '/' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($raw)))}
}

# The coordinator holds this host-wide lease across integration and heavy checks.
# A second machine must verify live refs and coordinate with the same registered owner.
function Enter-EpicCoordinator {
    $mutex = [Threading.Mutex]::new($false,'Swypetris-Epic-Integration')
    try {
        if (!$mutex.WaitOne(0)) { throw 'Another coordinator is active. Requeue integration.' }
        $mutex
    } catch { $mutex.Dispose(); throw }
}

function Complete-EpicDelivery {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]$Client, [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][string]$MainProject, [Parameter(Mandatory)][string]$Base,
        [Parameter(Mandatory)][int]$PullRequestNumber, [Parameter(Mandatory)][string]$EvidencePath,
        [Parameter(Mandatory)][hashtable]$Comments, [string]$Python='python'
    )
    $ErrorActionPreference='Stop'
    $policy = Read-EpicPolicy $Project $Base
    $repo = 'RoyMatus/Swypetris'
    $pr = Invoke-GitHubRest $Client Get "pulls/$PullRequestNumber"
    $merge = $pr.merge_commit_sha
    $viewer = (Invoke-GitHubGraphQL $Client 'query { viewer { login } }' @{}).viewer.login
    $main = (Invoke-GitHubRest $Client Get 'git/ref/heads/main').object.sha
    if (!$policy -or $Client.Repository -cne $repo -or $viewer -cne $policy.owner -or
        $pr.user.login -cne $policy.owner -or $pr.head.ref -cne $policy.branch -or $pr.head.repo.full_name -cne $repo -or
        $pr.base.repo.full_name -cne $repo -or $pr.base.ref -cne 'main' -or $pr.number -ne $PullRequestNumber -or
        $pr.html_url -cne "https://github.com/$repo/pull/$PullRequestNumber" -or !$pr.merged -or $pr.state -ne 'closed' -or
        $merge -cnotmatch '^[a-f0-9]{40}\z' -or $main -cne $merge) { throw 'Unconfirmed main delivery or coordinator.' }

    # Require the fetched squash object and compare its entire tree to the verified PR head.
    $head = $pr.head.sha
    if ((Invoke-CheckedGit $Project @('rev-parse',"$merge^")) -cne $Base -or
        (Invoke-CheckedGit $Project @('rev-parse',"$merge^{tree}")) -cne (Invoke-CheckedGit $Project @('rev-parse',"$head^{tree}"))) {
        throw 'Squash tree or parent mismatch. Preserve integration and verify again.'
    }
    Import-Module (Join-Path $PSScriptRoot '../LocalVerification.psm1')
    $null = Assert-LocalVerificationEvidence -Project $Project -EvidencePath $EvidencePath -BaseSha $Base -HeadSha $head -RequireFull -PullRequestNumber $PullRequestNumber -Python $Python
    $local = Invoke-CheckedGit $MainProject @('rev-parse','HEAD')
    if ((Invoke-CheckedGit $MainProject @('branch','--show-current')) -cne 'main' -or $local -cnotin @($Base,$merge) -or
        (Invoke-CheckedGit $MainProject @('remote','get-url','origin')) -cnotin @("git@github.com:$repo.git","https://github.com/$repo.git") -or
        (Invoke-CheckedGit $MainProject @('status','--porcelain'))) { throw 'Preserve changed or unrelated main checkout.' }
    $graph = Get-IssueGraph -Client $Client -IssueNumbers (@($policy.epic)+@($policy.required)) -IncludeContent
    if ($graph.ProjectAccessError) { throw $graph.ProjectAccessError }
    if (!$graph.Complete -or ($graph.Issues[0].Children -join ',') -cne ($policy.required -join ',')) { throw 'Changed epic scope.' }
    $update = Join-Path $PSScriptRoot '../Update-Issue.ps1'
    $requests = foreach ($number in $policy.required) {
        $child = @($graph.Issues | Where-Object Number -eq $number)
        $comment = $Comments[[int]$number]
        if ($child.Count -ne 1 -or $child[0].ParentIssue -ne $policy.epic -or $child[0].State -ne 'closed' -or
            $child[0].StateReason -ne 'completed' -or $child[0].ProjectStatus -notin @('Testing','Done') -or
            [string]::IsNullOrWhiteSpace($comment) -or @($child[0].ClosingPullRequests | Where-Object {
                $_.number -eq $PullRequestNumber -and $_.merged -and $_.mergeCommit.oid -ceq $merge -and $_.repository.nameWithOwner -ceq $repo
            }).Count -ne 1) { throw "Unconfirmed delivery for #$number." }
        $request = @{IssueNumber=[int]$number;Status='Done';PullRequestUrl=$pr.html_url;Comment=$comment}
        $null = & $update @request -WhatIf
        $request
    }
    if (!$PSCmdlet.ShouldProcess("$repo PR #$PullRequestNumber",'Confirm completion comments, statuses and fast-forward main')) { return }
    foreach ($request in $requests) { $null = & $update @request }
    if ($local -cne $merge) {
        if ((Invoke-CheckedGit $MainProject @('branch','--show-current')) -cne 'main' -or
            (Invoke-CheckedGit $MainProject @('rev-parse','HEAD')) -cne $local -or
            (Invoke-CheckedGit $MainProject @('status','--porcelain'))) { throw 'Main changed. Reinspect before resuming.' }
        $null = Invoke-CheckedGit $MainProject @('merge','--ff-only',$merge)
    }
    if ((Invoke-CheckedGit $MainProject @('rev-parse','HEAD')) -cne $merge) { throw 'Local main not confirmed.' }

    # Preview the integration worktree alone. Separate worker worktrees require their own review.
    $branch = $policy.branch
    $root = [IO.Path]::GetFullPath($Project).TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
    $retained = ![IO.Path]::GetFullPath($EvidencePath).StartsWith($root,[StringComparison]::OrdinalIgnoreCase)
    $open = @(Invoke-GitHubRestPaged $Client "pulls?state=open&head=RoyMatus:$branch")
    $open += @(Invoke-GitHubRestPaged $Client "pulls?state=open&base=$branch")
    $preview = 'Hold'
    if ($retained -and !$open.Count -and (Invoke-CheckedGit $Project @('branch','--show-current')) -ceq $branch -and
        (Invoke-CheckedGit $Project @('rev-parse','HEAD')) -ceq $head -and !(Invoke-CheckedGit $Project @('status','--porcelain','--ignored'))) {
        $preview = 'ReviewIntegrationWorktree'
    }
    [pscustomobject]@{Main=$merge; Completed=$policy.required; CleanupPreview=$preview; Branch=$branch}
}

Export-ModuleMember -Function Get-EpicDeliveryRoute, Enter-EpicCoordinator, Complete-EpicDelivery
