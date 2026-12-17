BeforeAll {
    $cli=Join-Path $PSScriptRoot '../Get-TaskGuidance.ps1'
    $schema=Get-Content -Raw (Join-Path $PSScriptRoot '../harness/task-guidance-v1.schema.json')
    $module=Import-Module (Join-Path $PSScriptRoot '../harness/TaskGuidance.psm1') -Force -PassThru
}
Describe 'Guidance command' {
    It 'reads offline without issuing a network, profile, device or write command' {
        $trace=[Collections.Generic.List[string]]::new()
        $before=[Environment]::GetEnvironmentVariable('GIT_OPTIONAL_LOCKS','Process')
        $r=& $module {
            param($trace)
            function New-GitHubClient { $trace.Add('credentials') }
            function Invoke-GitHubRest { $trace.Add('network') }
            function Read-GuidanceGraph { $trace.Add('graph') }
            function New-Item { $trace.Add('file') }
            function Set-Content { $trace.Add('write') }
            function Start-Process { $trace.Add('process') }
            function git {
                $trace.Add(($args -join ' '))
                if ($args -contains 'rev-parse') { 'a'*40 }
                elseif ($args -contains 'branch') { 'main' }
                elseif ($args -contains 'show') { '2026-03-01T10:00:00Z' }
                elseif ($args -contains 'cat-file') { $global:LASTEXITCODE=1; return }
                $global:LASTEXITCODE=0
            }
            Get-TaskGuidance -Number 357 -Offline
        } $trace
        $trace.Count | Should -BeGreaterThan 0
        foreach ($command in $trace) {
            $command | Should -Match '^--no-optional-locks .+ (rev-parse|branch --show-current|status|show|diff|cat-file|merge-base)( |$)'
        }
        [Environment]::GetEnvironmentVariable('GIT_OPTIONAL_LOCKS','Process') | Should -BeExactly $before
        $r.complete | Should -BeFalse
        $r.gaps | Should -Contain 'RunExecutionProfile'
    }
    It 'retains a failed Project access decision for later reads' {
        $spy=@{reads=0}
        & $module {
            param($spy)
            function Get-IssueGraph {
                param($Client,$IssueNumbers,[switch]$IncludeContent,[switch]$SkipProject)
                if (!$SkipProject) { $spy.reads++ }
                @{ProjectAccessError='ProjectAccessError';Issues=@(@{Number=1;Complete=$false});Relations=@{OutsideScope=@()}}
            }
            function Test-IssueRelations { @{Complete=$true} }
            try {
                $null=Read-GuidanceGraph @{} 1 $false
                $null=Read-GuidanceGraph @{} 1 $false
            } finally { $script:projectDenied=$null }
        } $spy
        $spy.reads | Should -Be 1
    }
    It 'provides stable schema-valid offline advice without publishing private content' {
        $json=& $cli 357 -Offline -Json
        Test-Json -Json $json -Schema $schema -ErrorAction Stop | Should -BeTrue
        $json | Should -BeExactly (& $cli -IssueNumber 357 -Offline -Json)
        $json | Should -Not -Match 'C:\\|Authorization|Bearer |serial|model'
        (& $cli -EpicNumber 357 -Offline) -join ' ' | Should -Match '#357 Unknown'
    }
}
