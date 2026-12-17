BeforeAll {
    $priorExit=$global:LASTEXITCODE
    $priorScenario=Get-Variable deliveryScenario -Scope Global -ErrorAction SilentlyContinue
    if ($priorScenario) { $priorValue=$priorScenario.Value }
    $fixture=Join-Path $TestDrive 'delivery'
    $tools=Join-Path $fixture 'tools'
    $null=New-Item -ItemType Directory -Force "$tools/harness"
    foreach ($file in 'Manage-PullRequest.ps1','LocalVerification.psm1','Update-Issue.ps1') {
        Copy-Item "$PSScriptRoot/../$file" $tools
    }
    foreach ($file in 'EpicDelivery','IssueGraph','IssueRelations','ProjectReader','IssueOperations','IssueLinks') {
        Copy-Item "$PSScriptRoot/../harness/$file.psm1" "$tools/harness"
    }
    Copy-Item "$PSScriptRoot/fixtures/harness/DeliveryGitHub.psm1" "$tools/GitHub-Api.psm1"
    $manage="$tools/Manage-PullRequest.ps1"
    $update="$tools/Update-Issue.ps1"
    $validator="$TestDrive/validator.ps1"
    # Isolate object storage and the Python validator at their process boundaries.
    # The PR route must propagate --full through the actual PowerShell adapter.
    @'
$s=$global:deliveryScenario
$s.full+=('--full' -cin $args)
if ('--full' -cin $args -and $s.mode -ne 'Full') { exit 1 }
exit 0
'@ | Set-Content $validator
    @'
function Invoke-CheckedGit($Project,$Arguments) {
    $s=$global:deliveryScenario
    switch ($Arguments[0]) {
        'ls-tree' { if ($s.policy) { 'publishing/epic-delivery.json' } }
        'show' { $s.policy | ConvertTo-Json -Compress }
        'rev-parse' {
            if ($Arguments[1] -eq 'HEAD') { if ($Project -like '*/main') { $s.local } else { $s.pr.head.sha } }
            elseif ($Arguments[1].EndsWith('^')) { $s.pr.base.sha }
            else { 'f'*40 }
        }
        'branch' { if ($Project -like '*/main') { 'main' } else { $s.pr.head.ref } }
        'remote' { 'git@github.com:RoyMatus/Swypetris.git' }
        'status' {}
        'merge' {
            if ($Arguments[1] -ne '--ff-only' -or $Arguments[2] -ne $s.remote) { throw 'Unsafe advance' }
            $s.local=$s.remote; $s.advances++
        }
        default { throw 'Unexpected Git use' }
    }
}
'@ | Set-Content "$tools/Verification.psm1"
    @'
function Assert-EpicContributions($Project,$Base,$Head,$Contributions,$Python) {
    if (($Contributions.issue -join ',') -ne '170,171') { throw 'Wrong contributions' }
}
'@ | Set-Content "$tools/harness/EpicContributions.psm1"
}
AfterAll {
    $prefix=[IO.Path]::GetFullPath($fixture)+[IO.Path]::DirectorySeparatorChar
    Get-Module -All | Where-Object { $_.Path -and $_.Path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) } | Remove-Module -Force
    if ($priorScenario) { $global:deliveryScenario=$priorValue }
    else { Remove-Variable deliveryScenario -Scope Global -ErrorAction SilentlyContinue }
    $global:LASTEXITCODE=$priorExit
}
Describe 'Offline delivery through the merger, graph adapter and issue writer' {
    BeforeEach {
        $base='a'*40; $head='c'*40; $repo=@{full_name='RoyMatus/Swypetris'}
        $pr=@{number=91;state='open';merged=$false;mergeable=$true;body="Closes #170`nCloses #171"
            user=@{login='RoyMatus'};html_url='https://github.com/RoyMatus/Swypetris/pull/91'
            head=@{sha=$head;ref='codex/epic-160-integration';repo=$repo};base=@{sha=$base;ref='main';repo=$repo}}
        $policy=@{schema=1;mode='Integrated';epic=160;owner='RoyMatus';branch=$pr.head.ref;required=@(170,171)}
        $global:deliveryScenario=$s=@{
            pr=$pr;policy=$policy;closes=@(170,171);parent=@{id='I160';number=160;repository=@{nameWithOwner='RoyMatus/Swypetris'}}
            local=$base;remote=$base;reads=0;advances=0;writes=@();full=@();mode='Full'
            comments=@{170=@();171=@()};status=@{160='Testing';170='Testing';171='Testing'}
        }
        $plan="$TestDrive/plan.json"
        @{schema=1;epic=160;owner='RoyMatus';branch=$policy.branch;head=$head;base=$base;pullRequest=91
          contributions=@(foreach ($n in 170,171) { @{issue=$n;tested='b'*40;branch="codex/$n-work"} })
        } | ConvertTo-Json -Depth 6 | Set-Content $plan
        $params=@{PullRequestNumber=91;Python=$validator;EvidencePath="$TestDrive/evidence.json";EpicDeliveryPath=$plan}
        $finish=@{IssueNumber=170;PullRequestUrl=$pr.html_url;Comment='Checked fixture.';Status='Done'}
        @{result='passed';selection=@{mode='full'}} | ConvertTo-Json | Set-Content $params.EvidencePath
    }
    It 'repairs a closed Testing issue exactly once on <route> delivery despite lost acknowledgements' -ForEach @(
        @{route='standalone'},@{route='sequential child'}
    ) {
        $s.policy=$null; $s.mode='PR'; $s.closes=@(170)
        if ($route -eq 'standalone') { $s.parent=$null }
        $pr.head.ref='codex/170-work'; $pr.body='Closes #170'
        $params.Remove('EpicDeliveryPath')
        (& $manage @params -Action Inspect).DeliveryMode | Should -BeExactly Sequential
        $null=& $manage @params -Action Merge -WhatIf
        $s.writes.Count | Should -Be 0
        $null=& $manage @params -Action Merge
        $interrupted=& $update -IssueNumber 170 -Inspect -IncludeContent
        $interrupted.StateReason | Should -BeExactly completed
        $interrupted.ProjectStatus | Should -BeExactly Testing
        $interrupted.CommentCount | Should -Be 0
        $null=& $update @finish -WhatIf
        $s.writes.Count | Should -Be 1
        $s.loseAck=$true
        $steps=@(& $update @finish)
        $steps.Recovered | Should -Be @($true,$true)
        @(& $update @finish).Count | Should -Be 0
        $s.writes | Should -Be @('pulls/91/merge','issues/170/comments','status/card170')
        $s.comments[170].Count | Should -Be 1
        $s.status[170] | Should -BeExactly Done
        $s.status[171] | Should -BeExactly Testing
        $s.full | Should -Be @($false,$false,$false,$false)
    }
    It 'checks integrated delivery twice and reconciles each real command once across replay' {
        (& $manage @params -Action Inspect).DeliveryMode | Should -BeExactly Integrated
        $null=& $manage @params -Action Merge
        $s.full | Should -Be @($true,$true,$true)
        $s.writes | Should -Be @('pulls/91/merge')
        Import-Module "$tools/harness/EpicDelivery.psm1" -Force
        $resume=@{Client=@{Repository='RoyMatus/Swypetris'};Project=$fixture;MainProject="$TestDrive/main";Base=$base
            Python=$validator;PullRequestNumber=91;EvidencePath=$params.EvidencePath;Comments=@{170='A';171='B'}}
        $s.loseAck=$true
        $null=Complete-EpicDelivery @resume
        $null=Complete-EpicDelivery @resume
        $s.writes | Should -Be @('pulls/91/merge','issues/170/comments','status/card170','issues/171/comments','status/card171')
        $s.status[160] | Should -BeExactly Testing
        $s.advances | Should -Be 1
        $s.local | Should -BeExactly ('d'*40)
    }
    It 'makes no write after <failure>' -ForEach @(
        @{failure='a late main change';expected='*Base advanced*'}
        @{failure='a stalled comment cursor';expected='*Stalled comments pagination*'}
        @{failure='a PR report claiming full Android';expected='*evidence rejected*'}
    ) {
        switch ($failure) {
            'a late main change' { $s.late=$true }
            'a stalled comment cursor' { $s.broken=$true }
            'a PR report claiming full Android' { $s.mode='PR' }
        }
        { & $manage @params -Action Merge } | Should -Throw $expected
        $s.writes.Count | Should -Be 0
        $s.advances | Should -Be 0
    }
}
