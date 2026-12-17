BeforeAll {
    $module = Import-Module "$PSScriptRoot/../harness/TaskGuidance.psm1" -Force -PassThru
    function Get-TestChecks {
        & $module {
            param($git,$path,$dir,$spy)
            function Invoke-GuidanceVerifier($Python,$Project,$Action,$Arguments) {
                $spy.calls += $Action
                if ($Action -eq 'plan') {
                    $spy.mode = $Arguments[-1]
                    return $spy.plan
                }
                if ($Action -ne 'validate' -or $spy.reject) { throw 'Private-log-content' }
            }
            Get-GuidanceChecks $dir $git 'python' $path 42
        } $facts $path $TestDrive $spy
    }
    function Write-Original {
        $report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path
    }
}
Describe 'Guidance on original verification evidence' {
    BeforeEach {
        $spy = @{calls=@();plan=@{schema=1;purpose='PR';requiresFull=$false;selection=@{mode='none'}
            stages=@('whitespace','python','pester');reasons=@(@{reason='local-tools';path='Private-log-content'})}}
        $facts=@{Head=('a'*40);Base=('b'*40);Branch='safe';Dirty=$false;KnownCommits=@(('a'*40),('b'*40))
            Mode='Sequential';ChangedPaths=@('tools/tests/Foo.Tests.ps1');Main=('b'*40)}
        $dir = New-Item -ItemType Directory -Path (Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))
        $path = Join-Path $dir.FullName 'evidence.json'
        $report=@{schema=1;mode='PR';head=$facts.Head;base=$facts.Base;selection=@{mode='none'}
            platform='Windows';startedUtc='2026-02-01T10:01:02.0000000Z';result='passed'
            checks=@(@{name='whitespace';result='passed'},@{name='python';result='passed'},@{name='pester';result='passed'})}
    }
    It 'never relies on a stale base or changed report head' {
        $report.base = 'c'*40
        Write-Original
        (Get-TestChecks).state | Should -BeExactly Stale
    }
    It 'does not promote a passed candidate to final evidence' {
        $path=Join-Path $TestDrive 'candidate.json'
        Write-Original
        (Get-TestChecks).state | Should -BeExactly Interrupted
    }
    It 'only credits fresh or reused results after original validator success' {
        Write-Original
        $v = Get-TestChecks
        $v.state | Should -BeExactly Fresh
        $v.stages -join ',' | Should -BeExactly 'whitespace,python,pester'
        $v.reasons -join ',' | Should -BeExactly 'local-tools'
        $v.observedUtc | Should -BeExactly '2026-02-01T10:01:02.0000000Z'
        $report.checks[1].reuse = @{checkpoint='Private-log-content'}
        Write-Original
        $v = Get-TestChecks
        $v.state | Should -BeExactly Reused
        $v.reuse -join ',' | Should -BeExactly python
        ($v | ConvertTo-Json -Depth 10) | Should -Not -Match 'Private-log-content'
        $spy.calls -join ',' | Should -BeExactly 'plan,validate,plan,validate'
    }
    It 'reports rejection without leaking raw diagnostics or crediting any stage' {
        $spy.reject=$true
        $report.checks[1].reuse = @{checkpoint='Private-log-content'}
        Write-Original
        $v = Get-TestChecks
        $v.state | Should -BeExactly Unknown
        $v.reuse.Count | Should -Be 0
        ($v | ConvertTo-Json -Depth 10) | Should -Not -Match 'Private-log-content'
    }
    It 'distinguishes unavailable, failed and malformed original reports' {
        (Get-TestChecks).state | Should -BeExactly Unavailable
        $report.result='failed'
        Write-Original
        (Get-TestChecks).state | Should -BeExactly Failed
        '{' | Set-Content -LiteralPath $path
        (Get-TestChecks).state | Should -BeExactly Unknown
        $spy.calls -join ',' | Should -BeExactly 'plan,plan,plan'
    }
    It 'never credits a missing commit, changed main, dirty checkout or unknown integration route' {
        Write-Original
        $facts.Main='c'*40
        (Get-TestChecks).state | Should -BeExactly Unavailable
        $facts.KnownCommits += $facts.Main
        (Get-TestChecks).state | Should -BeExactly Stale
        $facts.Dirty=$true
        (Get-TestChecks).state | Should -BeExactly Stale
        $facts.Dirty=$false
        $facts.Mode='Unknown'
        (Get-TestChecks).state | Should -BeExactly Unknown
        $spy.calls.Count | Should -Be 0
    }
    It 'uses Full for integration without invoking a validator that writes temporary files' {
        $facts.Mode='Integrated'
        $spy.plan.purpose='Full'
        $spy.plan.requiresFull=$true
        $spy.plan.selection.mode='full'
        Write-Original
        $v = Get-TestChecks
        $spy.mode | Should -BeExactly Full
        $v.state | Should -BeExactly Unavailable
        $v.gaps | Should -Contain 'app-report-read-only'
        $v.reasons | Should -Contain 'explicit-full-required'
        $spy.calls -join ',' | Should -BeExactly plan
    }
    It 'does not follow a substituted Full or promoted report into the app validator' {
        $report.mode='Full'
        Write-Original
        (Get-TestChecks).state | Should -BeExactly Unavailable
        $report.mode='PR'
        $report.promotion=@{}
        Write-Original
        (Get-TestChecks).state | Should -BeExactly Unavailable
        $spy.calls -join ',' | Should -BeExactly 'plan,plan'
    }
}
