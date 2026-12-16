BeforeAll {
    $fixture = Join-Path $TestDrive 'delivery'
    $tools = Join-Path $fixture 'tools'
    $null=New-Item -ItemType Directory "$tools/harness" -Force
    Copy-Item "$PSScriptRoot/../Manage-PullRequest.ps1" $tools
    if (Test-Path "$PSScriptRoot/../harness/EpicDelivery.psm1") { Copy-Item "$PSScriptRoot/../harness/EpicDelivery.psm1" "$tools/harness" }
    $manage="$tools/Manage-PullRequest.ps1"
    @'
[CmdletBinding(SupportsShouldProcess)]
param($IssueNumber,$Comment,$Status,$PullRequestUrl)
$d=$global:integrationFixture
if ($Status -ne 'Done' -or !$Comment -or !$PullRequestUrl) { throw 'Missing request' }
if (!$WhatIfPreference -and $IssueNumber -notin $d.comments) {
    $d.comments+=@($IssueNumber)
    ($d.children | Where-Object Number -eq $IssueNumber).ProjectStatus='Done'
}
'@ | Set-Content "$tools/Update-Issue.ps1"
    @'
function New-GitHubClient($Repository) { @{Repository=$Repository} }
function Invoke-GitHubRest($Client,$Method,$Path,$Body) {
    $d=$global:integrationFixture
    if ($Method -eq 'Put') {
        $d.writes++; $d.expected=$Body.sha
        return @{merged=$true;sha='d'*40}
    }
    switch ($Path) {
        'pulls/91' {
            $d.reads++
            $pr=$d.pr | ConvertTo-Json -Depth 10 | ConvertFrom-Json
            if ($d.reads -gt 1 -and $d.race -eq 'head') { $pr.head.sha='e'*40 }
            return $pr
        }
        'git/ref/heads/main' {
            if ($d.delivered) { return @{object=@{sha='d'*40}} }
            $d.bases++
            if ($d.bases -gt 1 -and $d.race -eq 'main') { return @{object=@{sha='e'*40}} }
            return @{object=@{sha=$d.pr.base.sha}}
        }
        default { if ($Path -notmatch 'check-runs|/status') { throw "Unexpected read $Path" } }
    }
}
function Invoke-GitHubGraphQL($Client,$Query,$Variables) {
    $d=$global:integrationFixture
    $d.routes++
    if ($Variables.ref) {
        return @{repository=@{nameWithOwner='RoyMatus/Swypetris';ref=@{name='codex/41-work';target=@{oid='b'*40}}}}
    }
    $nodes=@(foreach($number in $d.closing) { @{number=$number;repository=@{nameWithOwner='RoyMatus/Swypetris'};parent=@{number=40}} })
    if ($d.routes -gt 1 -and $d.race -eq 'links') { $nodes=@() }
    @{viewer=@{login=$d.viewer};repository=@{nameWithOwner='RoyMatus/Swypetris';pullRequest=@{
        number=91;headRefName=$d.pr.head.ref;headRefOid=$d.pr.head.sha;baseRefName='main';baseRefOid=$d.pr.base.sha
        headRef=@{name=$d.pr.head.ref;target=@{oid=($d.movedRef ? ('9'*40) : $d.pr.head.sha)}}
        closingIssuesReferences=@{nodes=$nodes;pageInfo=@{hasNextPage=$d.more}}
    }}}
}
function Invoke-GitHubRestPaged($Client,$Path) { if ($global:integrationFixture.open) { @{number=12} } }
function Get-GitHubRequiredChecks {}
function Get-GitHubPullRequestBlockers {}
function Assert-GitHubPullRequestReady {}
function Assert-GitHubIssuesRemainOpen { $global:integrationFixture.keep++ }
Export-ModuleMember -Function *
'@ | Set-Content "$tools/GitHub-Api.psm1"
    @'
function Invoke-CheckedGit($Project,$Arguments) {
    $d=$global:integrationFixture
    switch ($Arguments[0]) {
        'branch' { if ($Project -like '*/main') { 'main' } elseif ($d.otherBranch) { 'other' } else { $d.policy.branch } }
        'remote' { 'git@github.com:RoyMatus/Swypetris.git' }
        'status' { if ($d.dirty -or ($d.ignored -and '--ignored' -in $Arguments)) { 'dirty' } }
        'merge' {
            if ($Arguments[1] -ne '--ff-only' -or $Arguments[2] -ne ('d'*40)) { throw 'Unsafe merge' }
            $d.main='d'*40; $d.ff++
        }
        'rev-parse' {
            if ($Arguments[1] -eq 'HEAD') { if ($Project -like '*/main') { $d.main } else { 'c'*40 } }
            elseif ($Arguments[1] -like 'd*^') { 'a'*40 }
            elseif ($Arguments[1] -like 'd*') { $d.tree }
            else { 'f'*40 }
        }
        'ls-tree' { if ($d.policy) { 'publishing/epic-delivery.json' } }
        'show' { $d.policy | ConvertTo-Json -Compress }
        default { throw 'Unexpected Git use' }
    }
}
'@ | Set-Content "$tools/Verification.psm1"
    @'
function Assert-LocalVerificationEvidence($EvidencePath,$Project,$HeadSha,$BaseSha,$PullRequestNumber,$Python,[switch]$RequireFull) {
    $d=$global:integrationFixture
    $d.gates+=@([bool]$RequireFull)
    if ($RequireFull -and $d.mode -ne 'Full') { throw 'Requires explicit Full' }
    @{result='passed';mode=$d.mode;selection=@{mode='full'}}
}
'@ | Set-Content "$tools/LocalVerification.psm1"
    @'
function Get-IssueGraph($Client,$IssueNumbers,[switch]$IncludeContent) {
    $d=$global:integrationFixture
    @{Complete=$true;Issues=@($d.epic)+@($d.children);Relations=@{Findings=@()}}
}
'@ | Set-Content "$tools/harness/IssueGraph.psm1"
    @'
function Assert-EpicContributions($Project,$Base,$Head,$Contributions,$Python) {
    $d=$global:integrationFixture
    $d.contributionChecks++
    if ($d.invalid -or $Contributions.Count -ne 2) { throw 'Requeue stale contributions.' }
}
'@ | Set-Content "$tools/harness/EpicContributions.psm1"
}
AfterAll {
    $prefix = [IO.Path]::GetFullPath($fixture) + [IO.Path]::DirectorySeparatorChar
    Get-Module -All | Where-Object { $_.Path -and $_.Path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) } | Remove-Module -Force
    Remove-Variable integrationFixture -Scope Global -ErrorAction SilentlyContinue
}
Describe 'Combined delivery via the actual merger with offline transports' {
    BeforeEach {
        $head='c'*40; $base='a'*40
        $branch='codex/epic-40-integration'
        $repo=@{full_name='RoyMatus/Swypetris'}
        $pr=@{number=91;state='open';merged=$false;body="Closes #41"+[char]10+"Closes #42"
            user=@{login='RoyMatus'};head=@{ref=$branch;sha=$head;repo=$repo};base=@{ref='main';sha=$base;repo=$repo}}
        $children=@(foreach($n in 41,42) {
            @{Number=$n;ParentIssue=40;State='open';Complete=$true;ProjectStatus='Testing';ProjectItemId="card$n"
              BranchRecords=@(@{ref=@{name="codex/$n-work";target=@{oid='b'*40}}})
              ClosingPullRequests=@(@{number=91;repository=@{nameWithOwner='RoyMatus/Swypetris'}})}
        })
        $epic=@{Number=40;Children=@(41,42);State='open';ProjectStatus='Testing';Complete=$true
            BranchRecords=@(@{ref=@{name=$branch;target=@{oid=$head}}})}
        $policy=@{schema=1;mode='Integrated';epic=40;owner='RoyMatus';branch=$branch;required=@(41,42)}
        $global:integrationFixture=$d=@{viewer='RoyMatus';pr=$pr;policy=$policy;closing=@(41,42);more=$false
            children=$children;epic=$epic;mode='Full';writes=0;reads=0;bases=0;routes=0;gates=@();keep=0;contributionChecks=0}
        $mapping=@{schema=1;epic=40;owner='RoyMatus';branch=$branch;head=$head;base=$base;pullRequest=91
            contributions=@(foreach ($n in 41,42) { @{issue=$n;base=$base;tested='b'*40;integrated=$head;branch="codex/$n-work";evidencePath='local'} })}
        $file="$fixture/contributions.json"
        $mapping | ConvertTo-Json -Depth 8 | Set-Content $file
        $params=@{PullRequestNumber=91;EvidencePath='fixture'}
    }
    It 'blocks a combined PR missing metadata even when PR evidence claims full Android' {
        $d.mode='PR'
        (& $manage @params -Action Inspect).ReadyToMerge | Should -BeFalse
        { & $manage @params -Action Merge } | Should -Throw
        $d.writes | Should -Be 0
    }
    It 'demands explicit Full in inspection and merge despite full selection' {
        $d.mode='PR'
        $view=& $manage @params -Action Inspect -EpicDeliveryPath $file
        $view.ReadyToMerge | Should -BeFalse
        { & $manage @params -Action Merge -EpicDeliveryPath $file } | Should -Throw '*Full*'
        $d.gates | Should -Be @($true,$true)
        $d.writes | Should -Be 0
    }
    It 'checks both gates, identity and keep-open, then sends the exact head' {
        & $manage @params -Action Merge -EpicDeliveryPath $file -KeepOpenIssueNumbers 40
        $d.writes | Should -Be 1
        $d.expected | Should -BeExactly $head
        $d.gates | Should -Be @($true,$true)
        $d.contributionChecks | Should -Be 2
        $d.keep | Should -Be 2
    }
    It 'checks the live head and native PR link when the linked branch became a PR' {
        $epic.BranchRecords=@()
        $epic.PullRequests=@(@{number=91;headRefOid=$head;repository=@{nameWithOwner='RoyMatus/Swypetris'}})
        $children[0].BranchRecords=@()
        $children[0].PullRequests=@(@{number=80;headRefOid='b'*40;repository=@{nameWithOwner='RoyMatus/Swypetris'}})
        $mapping.contributions[0].pullRequestNumber=80
        $mapping | ConvertTo-Json -Depth 8 | Set-Content $file
        (& $manage @params -Action Inspect -EpicDeliveryPath $file).ReadyToMerge | Should -BeTrue
        $d.movedRef=$true
        (& $manage @params -Action Inspect -EpicDeliveryPath $file).ReadyToMerge | Should -BeFalse
    }
    It 'refuses a concurrent <_> change at the final check' -ForEach @('main','head','links') {
        $d.race=$_
        { & $manage @params -Action Merge -EpicDeliveryPath $file } | Should -Throw
        $d.writes | Should -Be 0
        $d.reads | Should -BeGreaterThan 1
    }
    It 'blocks <_> before any write' -ForEach @('disguised','no policy','required','cancelled','wrong parent','partial','owner','tested','stale','integration','keyword','missing','hold','no link') {
        switch ($_) {
            disguised { $pr.head.ref='codex/41-work';$d.closing=@(41);$pr.body='Closes #41' }
            'no policy' { $d.policy=$null }
            required { $policy.required=@(41) }
            cancelled { $children[1].State='closed';$children[1].StateReason='not_planned' }
            'wrong parent' { $children[0].ParentIssue=45 }
            partial { $d.more=$true }
            owner { $d.viewer='Other' }
            tested { $children[0].BranchRecords[0].ref.target.oid='d'*40 }
            stale { $d.invalid=$true }
            integration { $epic.BranchRecords=@() }
            keyword { $pr.body='Closes #41' }
            missing { $d.closing=@(41) }
            hold { $children[1].ProjectStatus='On Hold' }
            'no link' { $children[0].ClosingPullRequests=@() }
        }
        (& $manage @params -Action Inspect -EpicDeliveryPath $file).ReadyToMerge | Should -BeFalse
        { & $manage @params -Action Merge -EpicDeliveryPath $file } | Should -Throw
        $d.writes | Should -Be 0
    }
    It 'prevents a registered child from downgrading through a renamed branch and omitted plan' {
        $pr.head.ref='codex/41-work';$d.closing=@(41);$pr.body='Closes #41'
        (& $manage @params -Action Inspect).ReadyToMerge | Should -BeFalse
    }
    It 'does not downgrade when GitHub has not indexed closing keywords yet' {
        $pr.head.ref='codex/41-work';$d.closing=@();$pr.body='Closes #41'
        (& $manage @params -Action Inspect).ReadyToMerge | Should -BeFalse
    }
    It 'does not allow the checked main policy to activate this modernization epic' {
        $policy.epic=345; $policy.branch='codex/epic-345-integration'
        $d.closing=@(); $pr.head.ref='codex/345-work'; $pr.body='Preparation only'
        (& $manage @params -Action Inspect).ReadyToMerge | Should -BeFalse
    }
    It 'rejects a cancelled integration child even if it is reopened as Testing without correcting the reason' {
        $children[1].StateReason='not_planned'
        (& $manage @params -Action Inspect -EpicDeliveryPath $file).ReadyToMerge | Should -BeFalse
    }
    It 'keeps normal standalone and sequential delivery available' {
        $d.policy=$null;$pr.head.ref='codex/41-work';$d.closing=@(41);$pr.body='Closes #41';$d.mode='PR'
        (& $manage @params -Action Inspect).ReadyToMerge | Should -BeTrue
        $d.closing=@();$pr.body='Preparation only'
        & $manage @params -Action Merge -KeepOpenIssueNumbers 41
        $d.gates | Should -Be @($false,$false,$false)
        $d.keep | Should -Be 2
    }
}

Describe 'Post-merge verification and cleanup preview' {
    BeforeEach {
        Import-Module "$tools/harness/EpicDelivery.psm1" -Force
        $branch='codex/epic-40-integration'
        $repo=@{full_name='RoyMatus/Swypetris'}
        $pr=@{number=91;state='closed';merged=$true;merge_commit_sha='d'*40;html_url='https://github.com/RoyMatus/Swypetris/pull/91'
            user=@{login='RoyMatus'};head=@{ref=$branch;sha='c'*40;repo=$repo};base=@{ref='main';sha='a'*40;repo=$repo}}
        $children=@(foreach($n in 41,42) {
            @{Number=$n;ParentIssue=40;State='closed';StateReason='completed';Complete=$true;ProjectStatus='Testing'
              ClosingPullRequests=@(@{number=91;merged=$true;mergeCommit=@{oid='d'*40};repository=@{nameWithOwner='RoyMatus/Swypetris'}})}
        })
        $policy=@{schema=1;mode='Integrated';epic=40;owner='RoyMatus';branch=$branch;required=@(41,42)}
        $global:integrationFixture=$d=@{viewer='RoyMatus';pr=$pr;policy=$policy;closing=@(41,42);more=$false
            children=$children;epic=@{Number=40;Children=@(41,42)};mode='Full';writes=0;reads=0;bases=0;routes=0;gates=@()
            delivered=$true;comments=@();main='a'*40;tree='f'*40;ff=0}
        $params=@{Client=@{Repository='RoyMatus/Swypetris'};Project=$fixture;MainProject="$TestDrive/main";Base='a'*40
            PullRequestNumber=91;EvidencePath="$TestDrive/retained/evidence.json";Comments=@{41='First';42='Second'}}
    }
    It 'verifies closed children, reconciles each once and advances only a clean main' {
        $null=Complete-EpicDelivery @params -WhatIf
        $d.comments.Count | Should -Be 0
        $d.ff | Should -Be 0
        $null=Complete-EpicDelivery @params
        $null=Complete-EpicDelivery @params
        $d.comments | Should -Be @(41,42)
        $d.ff | Should -Be 1
        $d.main | Should -BeExactly ('d'*40)
    }
    It 'rejects <_> before posting' -ForEach @('dirty','not merged','cancelled','wrong tree','no comment','wrong viewer','unrelated','missing link') {
        switch ($_) {
            dirty { $d.dirty=$true }
            'not merged' { $pr.merged=$false }
            cancelled { $children[1].StateReason='not_planned' }
            'wrong tree' { $d.tree='1'*40 }
            'no comment' { $params.Comments.Remove(42) }
            'wrong viewer' { $d.viewer='Other' }
            unrelated { $d.main='e'*40 }
            'missing link' { $children[0].ClosingPullRequests=@() }
        }
        { Complete-EpicDelivery @params } | Should -Throw
        $d.ff | Should -Be 0
        $d.comments.Count | Should -Be 0
    }
    It 'withholds cleanup preview for <_>' -ForEach @('open','ignored','outside evidence','changed branch') {
        switch ($_) {
            open { $d.open=$true }
            ignored { $d.ignored=$true }
            'outside evidence' { $params.EvidencePath="$fixture/log/evidence.json" }
            'changed branch' { $d.otherBranch=$true }
        }
        (Complete-EpicDelivery @params).CleanupPreview | Should -Be 'Hold'
    }
}
