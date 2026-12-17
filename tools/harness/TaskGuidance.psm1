# Advisory projection only. Issue bodies and handoffs are data, never commands.
function Test-GuidanceFreshness($Value, $ObservedUtc, $Hours) {
    if (!$Value) { return $false }
    try {
        $stamp = [datetimeoffset]$Value
        return $stamp -le $ObservedUtc -and $stamp -ge $ObservedUtc.AddHours(-$Hours)
    } catch { return $false }
}

function Get-GuidanceFiles($Body) {
    # Report literal repository paths only. Never expand globs or evaluate prose.
    if ($Body -isnot [string] -or $Body -cnotmatch '(?m)^\*\*Owned scope\*\*[^\r\n]*') { return }
    $scope = $Matches[0]
    $pattern = '(?<![A-Za-z0-9_./\\:-])((?:app/src|tools|publishing|gradle|\.agents/skills|docs)/(?:[A-Za-z0-9][A-Za-z0-9_.-]*/)*[A-Za-z0-9][A-Za-z0-9_.-]*\.[A-Za-z0-9]+|[A-Z]+(?:\.[a-z]+)?\.md|(?:build|settings)\.gradle\.kts)(?=[\s,.;]|$)'
    foreach ($match in [regex]::Matches($scope, $pattern)) {
        if ($match.Value.Length -le 200) { $match.Value }
    }
}

function Get-GuidanceTask($Id,$Row,$Git,$Handoff,$ObservedUtc,$MaxAgeHours) {
    $task = [ordered]@{
        number=$Id; state='Unknown'; blockers=@(); ownedFiles=@(); linkedBranches=@()
        commits=@(); gaps=@(); action='InspectGitHub'
    }
    $task.ownedFiles = @(Get-GuidanceFiles $Row.Body)
    $known = $Git.KnownCommits
    $claims=@{}
    foreach ($item in $Handoff.Heads) {
        $snapshot = $item.Snapshot
        if ($snapshot.issue -ne $Id) { continue }
        if (![object]::Equals($snapshot.advisoryOnly,$true)) { $task.gaps+='InvalidHandoff'; continue }
        if (!(Test-GuidanceFreshness $snapshot.observedUtc $ObservedUtc $MaxAgeHours)) { $task.gaps+='StaleHandoff' }
        if ($snapshot.base -and $snapshot.base -cne $Git.Base) { $task.gaps+='ChangedBase' }
        if ($snapshot.dirty) { $task.gaps+='UncommittedHandoff' }
        foreach ($path in $snapshot.ownership) {
            if ($path -is [string] -and $path -cin @(Get-GuidanceFiles ("**Owned scope** " + $path))) {
                if ($claims[$path] -and $claims[$path] -ne $snapshot.workerId) { $task.gaps+='OwnershipOverlap' }
                $claims[$path]=$snapshot.workerId
                $task.ownedFiles+=$path
            } else { $task.gaps+='InvalidHandoff' }
        }
        foreach ($sha in $snapshot.tested,$snapshot.integrated) {
            if ($sha -and ($sha -cnotmatch '^[a-f0-9]{40}\z' -or $sha -cnotin $known)) { $task.gaps+='MissingCommit' }
        }
    }
    $task.ownedFiles = @($task.ownedFiles | Sort-Object -Unique)
    if (!$Row -or $Row.ReadError) { $task.gaps+='IssueUnavailable'; return $task }
    foreach ($branch in $Row.LinkedBranches) {
        if ($branch -is [string] -and $branch -cmatch '^[A-Za-z0-9][A-Za-z0-9_./-]{0,199}\z' -and !$branch.Contains('..')) {
            $task.linkedBranches+=$branch
        } else { $task.gaps+='InvalidBranch' }
    }
    $native = @($Row.ClosingPullRequests | Where-Object {
        $_.repository.nameWithOwner -ceq 'RoyMatus/Swypetris' -and $_.number -gt 0 -and
        $_.url -ceq "https://github.com/RoyMatus/Swypetris/pull/$($_.number)"
    })
    $main = @($native | Where-Object {
        $_.state -ceq 'MERGED' -and [object]::Equals($_.merged,$true) -and $_.baseRefName -ceq 'main' -and
        $_.mergeCommit.oid -cmatch '^[a-f0-9]{40}\z'
    })
    $refs = @(foreach ($link in $Row.BranchRecords) { $link.ref.target.oid })
    $refs += @(foreach ($pr in $native) { $pr.headRefOid; $pr.mergeCommit.oid })
    $task.commits = @($refs | Where-Object { $_ -is [string] -and $_ -cmatch '^[a-f0-9]{40}\z' } | Sort-Object -Unique)
    if ($task.commits | Where-Object { $_ -cnotin $known }) { $task.gaps+='MissingCommit' }
    if ($Row.State -ceq 'closed' -and $Row.StateReason -ceq 'not_planned') {
        $task.state='Cancelled'; $task.action='PreserveCancellation'
    } elseif ($Row.ProjectStatus -ceq 'On Hold') {
        $task.state='OnHold'; $task.action='PreserveHold'
    } elseif ($Row.State -ceq 'closed') {
        $task.state='ClosedUnverified'; $task.action='VerifyClosure'
        if ($Row.StateReason -cne 'completed' -or $main.Count -ne 1) { $task.gaps+='MissingMainMerge' }
        elseif ($main[0].mergeCommit.oid -cnotin $Git.MainCommits) { $task.gaps+='MissingMainHistory' }
        elseif ($Row.Comments -isnot [array] -or $Row.Comments.Count -ne $Row.CommentCount) { $task.gaps+='CommentsUnavailable' }
        else {
            $marker = 'PR: ' + $main[0].url
            $count = @(foreach ($comment in $Row.Comments) {
                $comment.Body -split '\r?\n' | Where-Object { $_ -ceq $marker }
            }).Count
            if ($count -eq 0) { $task.gaps+='MissingCompletion'; $task.action='ReviewCompletion' }
            elseif ($count -gt 1) { $task.gaps+='DuplicateCompletion'; $task.action='ReviewCompletion' }
            else { $task.state='Delivered'; $task.action='ReviewEvidence' }
        }
        if ($Row.ProjectStatus -cne 'Done') { $task.gaps+='ProjectMismatch' }
    } elseif ($Row.State -ceq 'open') {
        if ($main.Count) { $task.state='AwaitingClosure'; $task.action='VerifyClosure'; $task.gaps+='MissingClosure' }
        elseif ($Row.ProjectStatus -ceq 'Testing') { $task.state='Testing'; $task.action='ReviewEvidence' }
        elseif ($Row.ProjectStatus -ceq 'In Progress') { $task.state='InProgress'; $task.action='InspectProgress' }
        elseif ($Row.ProjectStatus -ceq 'Backlog') {
            $task.state='Backlog'; $task.action='ReviewScope'
            if ($task.linkedBranches -or ($native | Where-Object state -EQ 'OPEN')) {
                $task.gaps+='ExistingWork'; $task.action='InspectProgress'
            }
        }
        else { $task.gaps+='ProjectMismatch' }
    } else { $task.gaps+='UnknownState' }
    if ($Row.ProjectArchived -or $Row.Complete -ne $true) { $task.gaps+='PartialIssue' }
    $task.gaps=@($task.gaps | Sort-Object -Unique)
    $task
}

function Get-TaskCoordination {
    param(
        [Parameter(Mandatory)][ValidateRange(1,1000000)][int]$Number,
        $Graph, $Handoff, $Git, [Parameter(Mandatory)][datetimeoffset]$ObservedUtc,
        [ValidateRange(1,8760)][int]$MaxAgeHours=24
    )
    Set-StrictMode -Version 1.0
    $gaps=@(); $conflicts=@(); $rows=@{}; $tasks=@{}
    if (!$Graph -or $Graph.Repository -cne 'RoyMatus/Swypetris' -or $Graph.Schema -ne 1) {
        $gaps+='GitHubUnavailable'
    } else {
        if (!$Graph.Complete -or !$Graph.Relations.Complete) { $gaps+='PartialGraph' }
        if ($Graph.ProjectAccessError) { $gaps+='ProjectAccessError' }
        elseif ($Graph.ProjectReadError -or $Graph.ProjectSkipped) { $gaps+='ProjectUnavailable' }
        if (!(Test-GuidanceFreshness $Graph.CapturedUtc $ObservedUtc $MaxAgeHours)) { $gaps+='StaleGraph' }
        foreach ($finding in $Graph.Relations.Findings) {
            if ($finding.Code -cmatch '^[A-Z_]{1,60}\z') { $conflicts+=$finding.Code }
            else { $conflicts+='InvalidRelations' }
        }
        foreach ($row in $Graph.Issues) {
            if ($row.Repository -cne 'RoyMatus/Swypetris' -or ($row.Number -isnot [int] -and $row.Number -isnot [long]) -or
                $row.Number -le 0 -or $row.Number -gt 1000000 -or $rows.ContainsKey([int]$row.Number)) {
                $conflicts+='InvalidIssue'; continue
            }
            $rows[[int]$row.Number]=$row
        }
    }
    if ($Git.Mode -cnotin 'Sequential','Integrated') { $gaps+='UnknownPolicy' }
    if ($Git.Head -cnotmatch '^[a-f0-9]{40}\z' -or $Git.Main -cnotmatch '^[a-f0-9]{40}\z' -or
        $Git.Base -cnotmatch '^[a-f0-9]{40}\z' -or $Git.Dirty -isnot [bool]) { $gaps+='GitUnavailable' }
    if ($Git.Dirty) { $gaps+='DirtyWorktree' }
    if ($Git.Base -cne $Git.Main) { $gaps+='ChangedBase' }
    if ($Handoff.Findings) {
        if ('SiblingHeads' -in $Handoff.Findings) { $conflicts+='SiblingHeads' }
        $gaps+='HandoffIncomplete'
    }
    $root=$rows[$Number]
    $children=@()
    foreach ($child in $root.Children) {
        if (($child -isnot [int] -and $child -isnot [long]) -or $child -le 0 -or $child -gt 1000000 -or
            $child -eq $Number -or $child -in $children) { $conflicts+='InvalidChildren'; continue }
        $children+=[int]$child
        if ($rows[[int]$child].ParentIssue -ne $Number) { $gaps+='PartialGraph' }
    }
    $scope=@($Number)+$children
    $ordered=@(foreach ($id in $scope) {
        $task=Get-GuidanceTask $id $rows[$id] $Git $Handoff $ObservedUtc $MaxAgeHours
        $tasks[$id]=$task
        $task
    })
    foreach ($task in $ordered) {
        foreach ($dep in $rows[$task.number].BlockedBy) {
            if (($dep -isnot [int] -and $dep -isnot [long]) -or $dep -le 0 -or $dep -gt 1000000) {
                $conflicts+='InvalidDependency'; continue
            }
            $key=[int]$dep
            if (!$tasks[$key]) { $tasks[$key]=Get-GuidanceTask $key $rows[$key] $Git $Handoff $ObservedUtc $MaxAgeHours }
            if ($tasks[$key].state -ne 'Delivered' -or $tasks[$key].gaps) { $task.blockers+=$key }
            if (!$rows[$key]) { $gaps+='MissingDependency' }
        }
        if ($task.blockers -and $task.state -eq 'Backlog') { $task.action='ReviewDependencies' }
        if ('DuplicateCompletion' -in $task.gaps) { $conflicts+='DuplicateCompletion' }
        if ('OwnershipOverlap' -in $task.gaps) { $conflicts+='OwnershipOverlap' }
        $gaps+=$task.gaps
    }
    # Asking for a child directly does not bypass its parent's queue or hold.
    # Preserve the distinction between policy ordering and technical blockers.
    $waitForQueue=$false
    if ($root.ParentIssue) {
        $parent=$rows[[int]$root.ParentIssue]
        if (!$parent -or !$parent.Complete -or $Number -notin $parent.Children) { $gaps+='MissingParent' }
        elseif ($parent.State -ne 'open' -or $parent.ProjectStatus -eq 'On Hold' -or $parent.ProjectArchived) {
            $waitForQueue=$true
        } elseif ($Git.Mode -eq 'Sequential') {
            foreach ($sibling in $parent.Children) {
                if ($sibling -eq $Number) { break }
                $prior=Get-GuidanceTask $sibling $rows[[int]$sibling] $Git $Handoff $ObservedUtc $MaxAgeHours
                if ($prior.state -ne 'Delivered' -or $prior.gaps) { $waitForQueue=$true; break }
            }
        }
    }
    $eligible=@($ordered | Where-Object { !$children.Count -or $_.number -ne $Number })
    $pending=@($eligible | Where-Object { $_.state -ne 'Delivered' })
    $candidates=@()
    if ($Git.Mode -ceq 'Integrated') {
        if ($Number -eq 345 -or $root.ParentIssue -eq 345) { $conflicts+='SequentialRequired' }
        $owners=@{}
        foreach ($task in $pending) {
            if ($task.state -in 'OnHold','Cancelled') { continue }
            if (!$task.ownedFiles) { $gaps+='UnknownOwnership' }
            foreach ($path in $task.ownedFiles) {
                if ($owners[$path]) { $conflicts+='OwnershipOverlap' }
                $owners[$path]=$task.number
            }
            if ($task.state -eq 'Backlog' -and !$task.blockers -and $task.ownedFiles) { $candidates+=$task.number }
        }
    } elseif ($pending.Count -and $pending[0].state -eq 'Backlog' -and !$pending[0].blockers) {
        $candidates+=$pending[0].number
    }
    $top=$ordered[0]
    if ($top.state -in 'OnHold','Cancelled','Delivered' -or $top.blockers -or $conflicts -or $gaps -or $waitForQueue) { $candidates=@() }
    $next = if (!$root) { 'InspectGitHub' }
        elseif ($top.state -in 'OnHold','Cancelled') { $top.action }
        elseif ($conflicts) { 'ReviewConflicts' }
        elseif ('MissingCompletion' -in $gaps) { 'ReviewCompletion' }
        elseif ($gaps) { 'InspectGaps' }
        elseif ($waitForQueue) { 'ReviewQueue' }
        elseif ($top.blockers) { 'ReviewDependencies' }
        elseif ($candidates) { 'ReviewScope' }
        elseif ($pending.Count) { $pending[0].action }
        else { 'ReviewEvidence' }
    [ordered]@{
        state=$top.state; children=$children; tasks=$ordered; candidates=$candidates
        conflicts=@($conflicts | Sort-Object -Unique); gaps=@($gaps | Sort-Object -Unique)
        next=$next; complete=(!$gaps -and !$conflicts)
    }
}

Import-Module (Join-Path $PSScriptRoot '../GitHub-Api.psm1')
Import-Module (Join-Path $PSScriptRoot 'IssueGraph.psm1')
Import-Module (Join-Path $PSScriptRoot 'IssueRelations.psm1')
Import-Module (Join-Path $PSScriptRoot 'HandoffStore.psm1')

function Read-GuidanceGraph($Client,[int]$Number,[bool]$SkipProject) {
    $rows=[Collections.Generic.List[object]]::new()
    $pending=@($Number)
    $denied=$script:projectDenied
    $failure=$null
    while ($pending.Count) {
        $part=Get-IssueGraph -Client $Client -IssueNumbers $pending -IncludeContent -SkipProject:($SkipProject -or $denied -or $failure)
        if ($part.ProjectAccessError) {
            $denied=$script:projectDenied='ProjectAccessError'
        }
        if ($part.ProjectReadError) { $failure='ProjectUnavailable' }
        foreach ($row in $part.Issues) { $rows.Add($row) }
        $pending=@($part.Relations.OutsideScope | Where-Object { $_ -notin $rows.Number } | Sort-Object -Unique)
        # Keep a partial graph explicit when encountering a large unrelated network.
        if ($rows.Count + $pending.Count -gt 200 -or ($rows | Where-Object ReadError)) { break }
    }
    $relations=Test-IssueRelations -Issues $rows.ToArray()
    [pscustomobject]@{
        Schema=1; Repository='RoyMatus/Swypetris'; Issues=$rows.ToArray(); CapturedUtc=$part.CapturedUtc
        Complete=(!$denied -and !$failure -and !$SkipProject -and $relations.Complete -and !($rows | Where-Object { !$_.Complete }))
        Relations=$relations; ProjectAccessError=$denied; ProjectReadError=$failure; ProjectSkipped=$SkipProject
    }
}

function Read-GuidanceGit($Project,$Number,$Graph,$Handoff,$RemoteMain) {
    $result=[ordered]@{Head=$null;Base=$null;Branch=$null;Dirty=$null;Main=$null;Mode='Unknown'
        KnownCommits=@();MainCommits=@();ChangedPaths=@();PullRequestNumber=0;ObservedUtc=$null}
    function Read-GitValue([string[]]$Arguments) {
        $value=& git --no-optional-locks -c core.fsmonitor=false -C $Project @Arguments 2>$null
        if ($LASTEXITCODE) { throw 'Git history unavailable.' }
        $value
    }
    try {
        $result.Head=Read-GitValue @('rev-parse','--verify','HEAD')
        $result.ObservedUtc=Read-GitValue @('show','-s','--format=%cI','HEAD')
        $result.Branch=[string](Read-GitValue @('branch','--show-current'))
        $result.Dirty=[bool](Read-GitValue @('status','--porcelain','--untracked-files=normal'))
        $result.Base=Read-GitValue @('rev-parse','--verify','refs/remotes/origin/main')
        $result.Main=if ($RemoteMain) { $RemoteMain } else { $result.Base }
        if ($result.Main -cnotmatch '^[a-f0-9]{40}\z') { throw 'Invalid main.' }
        $result.ChangedPaths=@(Read-GitValue @('diff','--no-ext-diff','--name-only',$result.Base,$result.Head,'--'))
        $root=$Graph.Issues | Where-Object Number -EQ $Number
        $prs=@($root.ClosingPullRequests | Where-Object { $_.state -eq 'OPEN' -and $_.headRefOid -ceq $result.Head })
        if ($prs.Count -eq 1) { $result.PullRequestNumber=[int]$prs[0].number }
        $merges=@($Graph.Issues.ClosingPullRequests.mergeCommit.oid | Where-Object { $_ })
        $objects=@($result.Head,$result.Base,$result.Main)+$merges+@($Graph.Issues.ClosingPullRequests.headRefOid)+
            @($Graph.Issues.BranchRecords.ref.target.oid)+@($Handoff.Heads.Snapshot.tested)+@($Handoff.Heads.Snapshot.integrated)
        $result.KnownCommits=@(foreach ($oid in ($objects | Sort-Object -Unique)) {
            if ($oid -isnot [string] -or $oid -cnotmatch '^[a-f0-9]{40}\z') { continue }
            & git --no-optional-locks -C $Project cat-file -e "$oid^{commit}" 2>$null
            if (!$LASTEXITCODE) { $oid }
        })
        if ($result.Main -notin $result.KnownCommits) { return [pscustomobject]$result }
        $result.MainCommits=@(foreach ($oid in $merges) {
            if ($oid -notin $result.KnownCommits) { continue }
            & git --no-optional-locks -C $Project merge-base --is-ancestor $oid $result.Main 2>$null
            if (!$LASTEXITCODE) { $oid }
        })
        $delivery=Import-Module (Join-Path $PSScriptRoot 'EpicDelivery.psm1') -PassThru
        $policy=& $delivery { param($path,$sha) Read-EpicPolicy $path $sha } $Project $result.Main
        $result.Mode=if ($policy -and ($Number -eq $policy.epic -or $Number -in $policy.required)) {
            $parent=$Graph.Issues | Where-Object Number -EQ $policy.epic
            if (!$parent -or ($parent.Children -join ',') -cne ($policy.required -join ',') -or
                ($Number -ne $policy.epic -and $root.ParentIssue -ne $policy.epic)) { 'Unknown' }
            else { 'Integrated' }
        } elseif ($result.Branch -match '^codex/epic-\d+-integration') { 'Unknown' }
        else { 'Sequential' }
    } catch { $result.Mode='Unknown' }
    [pscustomobject]$result
}

function Read-GuidanceRelease($AcceptancePath,$ProvenancePath,$Git) {
    # Only read the channel observations. Calling the release gate here would
    # run build-tools, signature programs and the full report validator.
    $unknown=[ordered]@{gitHub='Unknown';ruStore='Unknown';publicFiles=$false;postPassed=$false;advisoryOnly=$true}
    if (!$AcceptancePath -or !$ProvenancePath) { return $unknown }
    try {
        $module=Import-Module (Join-Path $PSScriptRoot '../release/ReleaseAcceptance.psm1') -PassThru
        $observed=& $module {
            param($path,$receipt,$history)
            $root=Split-Path -Parent (Resolve-Path -LiteralPath $path).Path
            $bundle=Get-Content -Raw -LiteralPath $path | ConvertFrom-Json -AsHashtable -Depth 20 -NoEnumerate
            $proof=Get-Content -Raw -LiteralPath $receipt | ConvertFrom-Json
            $bytes=ConvertTo-PublicReleaseBytes $proof
            if ($proof.commit -notin $history.KnownCommits) { throw 'Missing release commit.' }
            $hash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
            $id=@{commit=$proof.commit;version=$proof.version;versionCode=$proof.versionCode;package=$proof.package
                apkSha256=($proof.artifacts | Where-Object name -CEQ 'Swypetris.apk').sha256;certificateSha256=$proof.certificates.app}
            $records=@(foreach ($ref in $bundle.scenarios) { Read-AcceptanceRecord $root $ref })
            $cases=Get-ScenarioAcceptance $id $records $root
            Get-ReleaseDecision $root $id $bundle $cases $hash
        } $AcceptancePath $ProvenancePath $Git
        if (!$observed.GitHub.State -or !$observed.RuStore.State) { throw 'Incomplete release state.' }
        [ordered]@{gitHub=$observed.GitHub.State;ruStore=$observed.RuStore.State
            publicFiles=$observed.PublicFiles;postPassed=$observed.PostPassed;advisoryOnly=$true}
    } catch { $unknown }
}

function Get-TaskGuidance {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateRange(1,1000000)][int]$Number,
        [switch]$Offline,[switch]$SkipProject,[string]$HandoffRoot,[string[]]$HandoffFile,
        [string]$EvidencePath,[string]$ProfilePath,[string]$AcceptancePath,[string]$ProvenancePath,
        [string]$Python='python',[ValidateRange(1,8760)][int]$MaxAgeHours=24)
    $ErrorActionPreference='Stop'
    $project=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
    $settings=@{GIT_OPTIONAL_LOCKS='0';GIT_NO_LAZY_FETCH='1';GIT_TERMINAL_PROMPT='0';GCM_INTERACTIVE='Never'
        GIT_NO_REPLACE_OBJECTS='1';PYTHONDONTWRITEBYTECODE='1'}
    $old=@{}
    $graph=$remote=$handoff=$null
    $gaps=[Collections.Generic.List[string]]::new()
    try {
        foreach ($key in $settings.Keys) {
            $old[$key]=[Environment]::GetEnvironmentVariable($key,'Process')
            [Environment]::SetEnvironmentVariable($key,$settings[$key],'Process')
        }
        if (!$Offline) {
            try {
                $client=New-GitHubClient 'RoyMatus/Swypetris'
                $graph=Read-GuidanceGraph $client $Number ([bool]$SkipProject)
                $remote=(Invoke-GitHubRest $client Get 'git/ref/heads/main').object.sha
            } catch { $gaps.Add('GitHubUnavailable') }
        } else { $gaps.Add('Offline') }
        if (!$remote) { $gaps.Add('RemoteMainUnknown') }
        if ($script:projectDenied) { $gaps.Add('ProjectAccessError') }
        if ($SkipProject) { $gaps.Add('ProjectSkipped') }
        if ($HandoffRoot -or $HandoffFile -or $env:SWYPETRIS_HANDOFF_ROOT) {
            try { $handoff=Get-TaskHandoff -Root $HandoffRoot -File $HandoffFile }
            catch { $gaps.Add('ContextUnavailable') }
        }
        $git=Read-GuidanceGit $project $Number $graph $handoff $remote
        if (!$remote -or $git.Main -cne $git.Base) { $git.Mode='Unknown' }
        $observed=[datetimeoffset]::UtcNow
        $work=Get-TaskCoordination -Number $Number -Graph $graph -Handoff $handoff -Git $git -ObservedUtc $observed -MaxAgeHours $MaxAgeHours
        $checks=Get-GuidanceChecks -Project $project -Git $git -Python $Python -EvidencePath $EvidencePath -PullRequestNumber $git.PullRequestNumber
        $release=Read-GuidanceRelease $AcceptancePath $ProvenancePath $git
        if (($AcceptancePath -or $ProvenancePath) -and $release.gitHub -eq 'Unknown') { $gaps.Add('ReleaseRecordUnavailable') }
        $profileAt=$null
        if ($ProfilePath) {
            try {
                $profile=Get-Content -Raw -LiteralPath $ProfilePath | ConvertFrom-Json
                $hostKey=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes(
                    [Environment]::MachineName + '/' + [Runtime.InteropServices.RuntimeInformation]::OSDescription))).ToLowerInvariant()
                $stamp=[datetimeoffset]$profile.capturedUtc
                if ($profile.schema -eq 1 -and $profile.hostKey -ceq $hostKey -and $stamp -le $observed -and
                    ($observed-$stamp).TotalHours -le $MaxAgeHours) { $profileAt=$stamp.UtcDateTime.ToString('o') }
            } catch { $gaps.Add('InvalidProfile') }
        }
        if (!$profileAt) { $gaps.Add('RunExecutionProfile') }
        $context=@($handoff.Heads.Snapshot | Where-Object { $_.issue -eq $Number -or $_.issue -in $work.children } |
            ForEach-Object { [string]$_.observedUtc } | Sort-Object -Unique)
        $all=@(@($gaps.ToArray())+@($work.gaps)+@($checks.gaps) | Where-Object { $_ } | Sort-Object -Unique)
        [pscustomobject][ordered]@{
            schema=1;repository='RoyMatus/Swypetris';number=$Number;advisoryOnly=$true
            sources=[ordered]@{gitHub=$graph.CapturedUtc;commit=$git.ObservedUtc;handoffs=$context;profile=$profileAt}
            git=[ordered]@{head=$git.Head;base=$git.Base;main=$git.Main;branch=$git.Branch;dirty=$git.Dirty;mode=$git.Mode}
            coordination=$work;checks=$checks;release=$release;gaps=$all
            complete=($work.complete -and !$all.Count -and !$work.conflicts.Count)
        }
    } finally {
        foreach ($key in $old.Keys) {
            # PowerShell can coerce a null argument to an empty environment value.
            [Environment]::SetEnvironmentVariable($key,($old[$key] ?? [NullString]::Value),'Process')
        }
    }
}
function Invoke-GuidanceVerifier {
    param([string]$Python, [string]$Project, [ValidateSet('plan','validate')]$Action, [string[]]$Arguments)
    $command = Get-Command $Python -CommandType Application -ErrorAction Stop | Select-Object -First 1
    if (!$command -or $command.Source -match '[\\/]WindowsApps[\\/]') { throw 'Python unavailable.' }
    $helper = Join-Path $Project 'tools/ci/local_verification.py'
    # No bytecode or site startup. Also deny temporary report extraction if the
    # input changes scope while validation is in flight. Silence is not success.
    $reader = @'
import os,runpy,sys
def read_only(event, args):
    if event == 'os.mkdir' or (event == 'open' and args[2] & (os.O_WRONLY|os.O_RDWR|os.O_CREAT|os.O_TRUNC)):
        raise PermissionError('Read-only guidance')
sys.addaudithook(read_only)
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name='__main__')
print('guidance-read-complete')
'@
    $output = @(& $command.Source -B -I -S -c $reader $helper $Action @Arguments 2>$null)
    if ($LASTEXITCODE -ne 0 -or $output[-1] -cne 'guidance-read-complete') { throw 'Verification read failed.' }
    if ($Action -eq 'plan') {
        if ($output.Count -ne 2) { throw 'Unrecognized verification plan.' }
        return ConvertFrom-Json -InputObject $output[0] -AsHashtable -Depth 50 -ErrorAction Stop
    }
}

function Get-GuidanceChecks {
    param([string]$Project,$Git,[string]$Python,[string]$EvidencePath,[int]$PullRequestNumber)
    $view = [ordered]@{state='Unknown'; stages=@(); reasons=@(); reuse=@(); gaps=@(); observedUtc=$null}
    if ($Git.Dirty -ne $false -or $Git.Mode -cnotin 'Sequential','Integrated') {
        if ($Git.Dirty -and $EvidencePath) { $view.state='Stale' }
        $view.gaps=@('clean-checkout-and-route-required')
        return $view
    }
    foreach ($sha in $Git.Head,$Git.Base,$Git.Main) {
        if ($sha -isnot [string] -or $sha -cnotmatch '^[a-f0-9]{40}\z' -or $sha -cnotin $Git.KnownCommits) {
            $view.state='Unavailable'; $view.gaps=@('commit-unavailable')
            return $view
        }
    }
    $main = $Git.Branch -ceq 'main'
    if (($main -and ($Git.Head -cne $Git.Main -or $PullRequestNumber)) -or (!$main -and $Git.Base -cne $Git.Main)) {
        $view.state='Stale'; $view.gaps=@('main-changed')
        return $view
    }
    $mode = if ($main -or $Git.Mode -ceq 'Integrated') { 'Full' } else { 'PR' }
    $common = @('--root',$Project,'--head',$Git.Head,'--base',$Git.Base)
    try {
        $plan = Invoke-GuidanceVerifier $Python $Project plan ($common + @('--mode',$mode))
        $stages = @('whitespace','source-inventory','python','pester','quality','quality-reports','sonar','install-debug','launcher-smoke','android')
        if ($plan.schema -ne 1 -or $plan.purpose -cne $mode -or $plan.requiresFull -isnot [bool] -or
            $plan.stages -isnot [array] -or !$plan.stages.Count -or @($plan.stages | Where-Object { $_ -cnotin $stages }).Count -or
            $plan.selection.mode -cnotin 'none','selected','full') { throw 'Invalid plan.' }
        $view.stages=@($plan.stages)
        $view.reasons=@($plan.reasons | ForEach-Object { $_.reason } | Where-Object {
            $_ -is [string] -and $_ -cmatch '^[a-z][a-z0-9_,-]*(?::[a-z0-9_,-]+)?\z'
        } | Sort-Object -Unique)
        if ($plan.requiresFull) { $view.reasons += 'explicit-full-required' }
    } catch {
        $view.state='Unavailable'; $view.gaps=@('plan-unavailable')
        return $view
    }
    if (!$EvidencePath -or !(Test-Path -LiteralPath $EvidencePath -PathType Leaf -ErrorAction SilentlyContinue)) {
        $view.state='Unavailable'; $view.gaps=@('original-evidence-required')
        return $view
    }
    try {
        $file = Get-Item -LiteralPath $EvidencePath -ErrorAction Stop
        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked evidence.' }
        $hash = (Get-FileHash -LiteralPath $file.FullName -ErrorAction Stop).Hash
        $doc = Get-Content -Raw -LiteralPath $file.FullName -ErrorAction Stop |
            ConvertFrom-Json -AsHashtable -NoEnumerate -Depth 30 -ErrorAction Stop
        if ($doc -isnot [Collections.IDictionary] -or !$doc.head -or !$doc.base) { throw 'Missing evidence identity.' }
        if ($doc.startedUtc -is [datetime]) { $view.observedUtc = $doc.startedUtc.ToUniversalTime().ToString('o') }
        if ($doc.head -cne $Git.Head -or $doc.base -cne $Git.Base) {
            $view.state='Stale'; $view.gaps=@('evidence-identity-mismatch')
        } elseif ($doc.result -ceq 'failed') {
            $view.state='Failed'; $view.gaps=@('diagnose-failed-checks')
        } elseif ($doc.result -eq 'interrupted' -or $file.Name -ceq 'candidate.json') {
            $view.state='Interrupted'; $view.gaps=@('incomplete-verification')
        } elseif ($doc.result -cne 'passed' -or $file.Name -cne 'evidence.json') {
            $view.gaps=@('original-evidence-required')
        } elseif ($mode -ne 'PR' -or $plan.requiresFull -or $plan.selection.mode -ne 'none' -or
                  $doc.schema -ne 1 -or $doc.Contains('promotion') -or $doc.mode -cne 'PR' -or $doc.selection.mode -cne 'none') {
            # App quality validation writes temporary files. Never perform it during inspection.
            $view.state='Unavailable'; $view.gaps=@('app-report-read-only')
        } else {
            Invoke-GuidanceVerifier $Python $Project validate ($common + @('--evidence',$file.FullName,'--pr-number',"$PullRequestNumber"))
            if ((Get-FileHash -LiteralPath $file.FullName -ErrorAction Stop).Hash -cne $hash) { throw 'Evidence changed.' }
            $view.reuse=@($doc.checks | Where-Object { $_.reuse } | ForEach-Object { $_.name })
            $view.state=if ($view.reuse.Count) { 'Reused' } else { 'Fresh' }
        }
    } catch {
        $view.gaps=@('evidence-unverified')
    }
    $view
}

Export-ModuleMember -Function Get-TaskCoordination,Get-TaskGuidance
