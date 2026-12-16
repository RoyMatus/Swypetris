BeforeAll {
    $scriptUnderTest = Join-Path $PSScriptRoot '../Save-SonarReceipt.ps1'
    $project = Join-Path $TestDrive 'project'
    $report = Join-Path $project 'build/sonar/report-task.txt'
    New-Item -ItemType Directory -Path (Split-Path $report) -Force | Out-Null
    Set-Content -LiteralPath $report @(
        'projectKey=RoyMatus_Swypetris'
        'serverUrl=https://sonarcloud.io'
        'ceTaskId=task-123'
        'ceTaskUrl=https://sonarcloud.io/api/ce/task?id=task-123'
    )
    $script:head = 'a' * 40
    $script:started = [DateTime]::UtcNow.AddMinutes(-3)
    $script:originalSonarToken = [Environment]::GetEnvironmentVariable('SONAR_TOKEN', 'Process')
    $script:logContent = 'SonarScanner completed successfully.'
    $script:logHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
        [Text.Encoding]::UTF8.GetBytes($script:logContent))).ToLowerInvariant()
}
AfterAll {
    [Environment]::SetEnvironmentVariable('SONAR_TOKEN', $script:originalSonarToken, 'Process')
}

Describe 'Save-SonarReceipt' {
    BeforeEach {
        Mock Invoke-RestMethod {
            param($Uri, $Method, $Headers)
            $uriValue = [uri]$Uri
            $uriValue.Host | Should -BeExactly 'sonarcloud.io'
            $Method | Should -BeExactly 'Get'
            $Headers.Authorization | Should -Match '^Bearer .+'
            switch -Regex ($uriValue.AbsolutePath) {
                '/api/ce/task$' {
                    return @{ task = @{ id='task-123'; componentKey='RoyMatus_Swypetris'; status='SUCCESS';
                        analysisId='analysis-789'; submittedAt=[datetime]::Now.AddMinutes(-1);
                        pullRequest='42'; } }
                }
                '/api/qualitygates/project_status$' { return @{ projectStatus = @{ status='OK' } } }
                '/api/project_pull_requests/list$' {
                    return @{ pullRequests = @(@{ key='42'; branch='feature/receipt'; base='main';
                        analysisDate=[datetime]::Now.AddSeconds(-30);
                        commit = @{ sha=$script:head } }) }
                }
                '/api/project_analyses/search$' {
                    return @{ analyses = @(@{ key='analysis-789'; date=[DateTimeOffset]::UtcNow.AddSeconds(-30).ToString('o');
                        revision=$script:head }) }
                }
                default { throw "Unexpected Sonar API path: $($uriValue.AbsolutePath)" }
            }
        }
    }

    It 'writes verified PR analysis identity, gate and log hash' {
        $out = Join-Path $TestDrive 'pr'
        New-Item -ItemType Directory -Path $out -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $out 'sonar.log') $script:logContent -NoNewline
        $env:SONAR_TOKEN = 'fixture-token'
        try {
            & $scriptUnderTest -Project $project -Head $script:head -Branch 'feature/receipt' `
                -PullRequestNumber 42 -OutputDirectory $out -StartedUtc $script:started
            $receipt = Get-Content (Join-Path $out 'sonar-receipt.json') -Raw | ConvertFrom-Json
            $receipt | Should -BeOfType [pscustomobject]
            $receipt.schema | Should -Be 1
            $receipt.projectKey | Should -BeExactly 'RoyMatus_Swypetris'
            $receipt.head | Should -BeExactly $script:head
            $receipt.branch | Should -BeExactly 'feature/receipt'
            $receipt.pullRequestNumber | Should -Be 42
            $receipt.base | Should -BeExactly 'main'
            $receipt.analysisId | Should -BeExactly 'analysis-789'
            $receipt.taskId | Should -BeExactly 'task-123'
            $receipt.status | Should -BeExactly 'OK'
            $receipt.logSha256 | Should -BeExactly $script:logHash
            Should -Invoke Invoke-RestMethod -Times 3 -Exactly
        } finally { [Environment]::SetEnvironmentVariable('SONAR_TOKEN', $script:originalSonarToken, 'Process') }
    }

    It 'verifies a main analysis using analyses search' {
        $out = Join-Path $TestDrive 'main'
        New-Item -ItemType Directory -Path $out -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $out 'sonar.log') $script:logContent -NoNewline
        $env:SONAR_TOKEN = 'fixture-token'
        try {
            Mock Invoke-RestMethod {
                param($Uri)
                if ([uri]$Uri -match '/api/ce/task\?') {
                    return @{ task = @{ id='task-123'; componentKey='RoyMatus_Swypetris'; status='SUCCESS';
                        analysisId='analysis-789'; submittedAt=[DateTimeOffset]::UtcNow.AddMinutes(-1).ToString('o'); branch='main' } }
                }
                if ([uri]$Uri -match '/api/qualitygates/project_status\?') { return @{ projectStatus=@{status='OK'} } }
                if ([uri]$Uri -match '/api/project_analyses/search\?') {
                    return @{ analyses=@(@{key='analysis-789'; date=[DateTimeOffset]::UtcNow.AddSeconds(-30).ToString('o'); revision=$script:head}) }
                }
                throw "Unexpected Sonar API path: $Uri"
            }
            & $scriptUnderTest -Project $project -Head $script:head -Branch 'main' -PullRequestNumber 0 `
                -OutputDirectory $out -StartedUtc $script:started
            $receipt = Get-Content (Join-Path $out 'sonar-receipt.json') -Raw | ConvertFrom-Json
            $receipt.pullRequestNumber | Should -Be 0
            $receipt.branch | Should -BeExactly 'main'
            Should -Invoke Invoke-RestMethod -Times 3 -Exactly
        } finally { [Environment]::SetEnvironmentVariable('SONAR_TOKEN', $script:originalSonarToken, 'Process') }
    }

    It 'rejects stale or wrong-commit analyses without writing a receipt' {
        $env:SONAR_TOKEN = 'fixture-token'
        try {
            Mock Invoke-RestMethod {
                param($Uri)
                if ([uri]$Uri -match '/api/ce/task\?') {
                    return @{ task = @{ id='task-123'; componentKey='RoyMatus_Swypetris'; status='SUCCESS';
                        analysisId='analysis-789'; submittedAt='2020-01-01T00:00:00+00:00'; branch='main' } }
                }
                if ([uri]$Uri -match '/api/qualitygates/project_status\?') { return @{ projectStatus=@{status='OK'} } }
                if ([uri]$Uri -match '/api/project_analyses/search\?') {
                    return @{ analyses=@(@{key='analysis-789'; date='2020-01-01T00:00:00+00:00'; revision=('b'*40)}) }
                }
                throw "Unexpected Sonar API path: $Uri"
            }
            $out = Join-Path $TestDrive 'stale'
            New-Item -ItemType Directory -Path $out -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $out 'sonar.log') $script:logContent -NoNewline
            { & $scriptUnderTest -Project $project -Head $script:head -Branch 'main' -PullRequestNumber 0 `
                -OutputDirectory $out -StartedUtc $script:started } | Should -Throw '*fresh*'
            Test-Path (Join-Path $out 'sonar-receipt.json') | Should -BeFalse
        } finally { [Environment]::SetEnvironmentVariable('SONAR_TOKEN', $script:originalSonarToken, 'Process') }
    }
}
