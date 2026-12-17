BeforeAll {
    $runner = Join-Path $PSScriptRoot '../Invoke-LocalChecks.ps1'
    $parseTokens = $null
    $parseErrors = $null
    $runnerAst = [System.Management.Automation.Language.Parser]::ParseFile($runner, [ref]$parseTokens, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) { throw "Invoke-LocalChecks.ps1 has PowerShell parse errors: $($parseErrors.Message -join '; ')" }
    $invokeCheckDefinition = @($runnerAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-Check' }, $true))
    if ($invokeCheckDefinition.Count -ne 1) { throw "Expected one production Invoke-Check definition, found $($invokeCheckDefinition.Count)." }
    . ([scriptblock]::Create($invokeCheckDefinition[0].Extent.Text))
    function Invoke-FakeLocalPython {
        $global:LASTEXITCODE = 0
        if ($args -contains 'plan') {
            $global:localGatePlan | ConvertTo-Json -Depth 8 -Compress
        } elseif ($args -contains 'validate') {
            $global:localGateValidated = $args
            if ($global:localGateTestReject) { $global:LASTEXITCODE = 1 }
        } elseif ($args -contains '-c') {
            '3.12.0'
        } elseif ($args -contains 'fingerprint') {
            @{schema=1;reusableStages=@('python')} | ConvertTo-Json -Compress
        } elseif ($args -contains 'record') {
            @{checkpointSha256=('a' * 64)} | ConvertTo-Json -Compress
        } elseif ($args -contains 'reuse') {
            throw 'Unexpected resume attempt'
        } elseif ($args -notcontains 'source-inventory') {
            "Checked $args"
        }
    }
    function Invoke-FakeLocalToolProcess {
        $global:LASTEXITCODE = 0
        if ($env:SWYPETRIS_TEST_PYTHON -ceq 'Invoke-FakeLocalPython') { 'Explicit test interpreter received' }
        "Windows tool fixture passed $args"
    }
    function Invoke-EmptyLocalToolProcess { $global:LASTEXITCODE = 0; '  ' }
    function Invoke-FakeLocalAdb {
        $global:LASTEXITCODE = 0
        if ($args -contains 'monkey') { 'Events injected: 1' } else { 'Success' }
    }
    function New-FixturePlan($case) {
        @{
            schema=1; purpose=$case.mode; stages=$case.stages; requiresFull=$case.requiresFull
            selection=@{mode=$case.android; android=$(if ($case.android -eq 'selected') { 'ru.itoltec.swypetris.SmokeTest,ru.itoltec.swypetris.GameUiTest' } else { '' })}
        }
    }
    function Invoke-FakeCheckpointCommand {
        $global:LASTEXITCODE = 0
        $operation = $args[1]
        if ($operation -eq 'reuse') {
            $global:localGateReuseCommandCount++
            $args | Should -Contain '--root'
            $args | Should -Contain '--stage'
            $args[([array]::IndexOf($args, '--root') + 1)] | Should -Be $global:localGateProject
            $stage = $args[([array]::IndexOf($args, '--stage') + 1)]
            $stage | Should -Be $global:localGateExpectedReusedStage
            $dependencyPath = $args[([array]::IndexOf($args, '--dependencies') + 1)]
            $dependencies = Get-Content -LiteralPath $dependencyPath -Raw | ConvertFrom-Json -AsHashtable
            $global:localGateCheckpointDependencies.Add($dependencies)
            if ($stage -eq 'quality-reports' -and $dependencies.quality -ne $global:localGateExpectedQualityDependency) {
                $global:localGateRejectReason = 'stale dependency'
            }
            if ($global:localGateRejectReason) {
                Write-Error $global:localGateRejectReason -ErrorAction Continue
                $global:LASTEXITCODE = 1
                return
            }
            @{name=$stage;result='passed';durationSeconds=17;log="$stage.log"
              reuse=@{origin='prior';originalDurationSeconds=17;validationSeconds=0.25}} | ConvertTo-Json -Compress
        } elseif ($operation -eq 'record') {
            $stage = $args[([array]::IndexOf($args, '--stage') + 1)]
            $store = $args[([array]::IndexOf($args, '--store') + 1)]
            $checkPath = $args[([array]::IndexOf($args, '--check') + 1)]
            $global:localGateRecordedCheck = Get-Content -LiteralPath $checkPath -Raw | ConvertFrom-Json -AsHashtable
            $global:localGateRecordedStage = $stage
            $global:localGateRecordedStore = $store
            @{checkpointSha256=$global:localGateRecordedHash} | ConvertTo-Json -Compress
        } else {
            throw "Unexpected fake checkpoint operation: $operation"
        }
    }
    function Invoke-FakeQualityCommand {
        $global:localGateQualityCommandCount++
        $build = Join-Path $global:localGateProject 'app/build'
        foreach ($relative in @('test-results/testDebugUnitTest','reports/jacoco','reports/detekt','outputs/apk')) {
            $directory = Join-Path $build $relative
            $null = New-Item -ItemType Directory -Path $directory -Force
            Set-Content -LiteralPath (Join-Path $directory 'fixture.txt') 'quality report'
        }
        $null = New-Item -ItemType Directory -Path (Join-Path $build 'reports') -Force
        Set-Content -LiteralPath (Join-Path $build 'reports/lint-results-debug.xml') '<lint/>'
        $global:LASTEXITCODE = $global:localGateQualityExitCode
        'Quality fixture output'
    }
    function Initialize-QualityCheckpointFixture {
        param([switch]$Mismatch,[switch]$Missing,[switch]$Truncated)
        $global:localGateRejectReason = $null
        $global:localGateQualityExitCode = 0
        $global:localGateProject = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $global:localGateOutput = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $global:localGateResume = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $global:localGateProject,$global:localGateOutput,$global:localGateResume -Force
        $global:localGateReportPaths = @('app/build/outputs/apk/debug/app-debug.apk','app/build/reports/detekt/fixture.sarif')
        foreach ($relative in $global:localGateReportPaths) {
            $path = Join-Path $global:localGateProject $relative
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force
            Set-Content -LiteralPath $path "prior $relative"
            $diagnosticParent = Join-Path $global:localGateOutput (Split-Path -Parent $relative)
            $null = New-Item -ItemType Directory -Path $diagnosticParent -Force
        }
        if ($Mismatch) { Set-Content -LiteralPath (Join-Path $global:localGateProject $global:localGateReportPaths[0]) 'changed live APK' }
        $boundReports = @{}
        foreach ($relative in $global:localGateReportPaths) {
            $boundReports[$relative] = (Get-FileHash -LiteralPath (Join-Path $global:localGateProject $relative) -Algorithm SHA256).Hash.ToLowerInvariant()
        }
        if ($Mismatch) { $boundReports[$global:localGateReportPaths[0]] = 'a' * 64 }
        $global:localGatePriorCheckpoint = Join-Path $global:localGateResume 'checkpoints/quality/checkpoint.json'
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $global:localGatePriorCheckpoint) -Force
        if ($Missing) { $global:localGateRejectReason = 'missing manifest' }
        elseif ($Truncated) {
            Set-Content -LiteralPath $global:localGatePriorCheckpoint '{"files":'
            $global:localGateRejectReason = 'truncated manifest'
        } else {
            @{files=$boundReports} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $global:localGatePriorCheckpoint
            if ($Mismatch) { $global:localGateRejectReason = 'live APK mismatch' }
        }
        $global:localGateExpectedQualityDependency = 'd' * 64
        $global:localGateRecordedHash = 'e' * 64
        $global:localGateCheckpointDependencies = [System.Collections.Generic.List[hashtable]]::new()
        $global:localGateReuseCommandCount = 0
        $global:localGateQualityCommandCount = 0
        $global:localGateRecordedCheck = $null
        $global:localGateRecordedStage = $null
        $global:localGateRecordedStore = $null
        $global:localGateExpectedReusedStage = 'quality'
        $global:localGateCheckpointHashes = @{}
        $global:localGateChecks = [System.Collections.Generic.List[object]]::new()
        $global:localGateCheckpointEnabled = $true
        $global:localGateResumeDirectory = $global:localGateResume
        $global:localGateResumeDocument = @{files=@{'checkpoints/quality/checkpoint.json'=$global:localGateExpectedQualityDependency;'checkpoints/quality-reports/checkpoint.json'=('f' * 64)}}
        $global:localGateOutputDirectory = $global:localGateOutput
        $global:localGatePython = 'Invoke-FakeCheckpointCommand'
        $global:localGateCheckpointHelper = 'fake-checkpoint-helper'
        $global:localGateFingerprintPath = Join-Path $global:localGateOutput 'fingerprint.json'
        Set-Content -LiteralPath $global:localGateFingerprintPath '{}'
        $global:localGateStarted = [datetime]::UtcNow
        $global:project = $global:localGateProject
        $global:OutputDirectory = $global:localGateOutput
        $global:resumeDirectory = $global:localGateResume
        $global:resumeDocument = $global:localGateResumeDocument
        $global:reusableStages = @('quality','quality-reports')
        $global:checkpointHashes = $global:localGateCheckpointHashes
        $global:checks = $global:localGateChecks
        $global:checkpointEnabled = $true
        $global:Python = $global:localGatePython
        $global:checkpointHelper = $global:localGateCheckpointHelper
        $global:fingerprintPath = $global:localGateFingerprintPath
        $global:started = $global:localGateStarted
        Push-Location $global:localGateProject
    }
}
Describe 'Local orchestrator completion transaction' {
    AfterEach {
        $fixtureRoot = Join-Path $TestDrive 'repo/tools'
        Get-Module -All | Where-Object {
            $_.Path -and (Split-Path -Parent $_.Path) -eq $fixtureRoot
        } | Remove-Module -Force
    }
    BeforeEach {
        $global:localGateTestReject = $false
        $global:localGateTestFail = $false
        $global:localGateCases = Get-Content (Join-Path $PSScriptRoot 'fixtures/verification-plans.json') -Raw | ConvertFrom-Json
        $global:localGatePlan = New-FixturePlan ($global:localGateCases | Where-Object name -eq 'documentation')
        $global:localGateValidated = $null
        Mock git {
            $global:LASTEXITCODE = 0
            if ($args -contains 'rev-parse') { 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' }
            if ($args -contains 'diff' -and $global:localGateTestFail) { $global:LASTEXITCODE = 1 }
        }
    }
    It 'previews every route without checks, preflight or evidence writes' {
        Mock Get-Process { throw 'Preview attempted a tool suite' }
        foreach ($case in $global:localGateCases) {
            $global:localGatePlan = New-FixturePlan $case
            $destination = Join-Path $TestDrive "preview-$($case.name)"
            $preview = & $runner -Mode $case.mode -BaseSha ('b'*40) -Python Invoke-FakeLocalPython -OutputDirectory $destination -Preview
            $preview.stages | Should -Be $case.stages
            $preview.requiresFull | Should -Be $case.requiresFull
            $preview.selection.mode | Should -Be $case.android
            Test-Path $destination | Should -BeFalse
        }
        Should -Invoke git -ParameterFilter { $args -contains 'diff' } -Times 0 -Exactly
        $global:localGateValidated | Should -BeNullOrEmpty
    }
    It 'rejects shared PR changes before analysis identity, device or tool checks' {
        foreach ($case in $global:localGateCases | Where-Object { $_.mode -eq 'PR' -and $_.requiresFull }) {
            $global:localGatePlan = New-FixturePlan $case
            $destination = Join-Path $TestDrive "blocked-$($case.name)"
            { & $runner -BaseSha ('b'*40) -Python Invoke-FakeLocalPython -OutputDirectory $destination } | Should -Throw '*-Mode Full*'
            Test-Path (Join-Path $destination 'candidate.json') | Should -BeFalse
        }
        Should -Invoke git -ParameterFilter { $args -contains 'diff' } -Times 0 -Exactly
    }
    It 'fails closed on an unknown stage' {
        $global:localGatePlan.stages += 'new-stage'
        $destination = Join-Path $TestDrive 'unknown'
        { & $runner -BaseSha ('b'*40) -Python Invoke-FakeLocalPython -OutputDirectory $destination } | Should -Throw '*stage*'
        Test-Path (Join-Path $destination 'evidence.json') | Should -BeFalse
    }
    It 'records actual ordered execution and PR identity for every executable route' {
        # Isolate all external programs and modules, including the Gradle wrapper.
        $fixtureTools = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'repo/tools') -Force
        $fixtureRunner = Join-Path $fixtureTools 'Invoke-LocalChecks.ps1'
        Copy-Item $runner $fixtureRunner
        '@echo Gradle fixture %*' | Set-Content (Join-Path $fixtureTools '../gradlew.bat') -Encoding ascii
        @'
function Assert-VerificationAnalysisIdentity { @{branch='fixture'} }
function Resolve-VerificationEnvironment {
    param([string]$Project,[bool]$RequiresAndroid)
    if ($RequiresAndroid) {
        $xml = New-Item -ItemType Directory -Path (Join-Path $Project 'app/build/outputs/androidTest-results/connected/debug') -Force
        Set-Content (Join-Path $xml 'TEST-Fixture.xml') '<testsuite/>'
        foreach ($entry in @('test-results/testDebugUnitTest','reports/jacoco','reports/detekt','outputs/apk')) {
            $null = New-Item -ItemType Directory -Path (Join-Path $Project "app/build/$entry") -Force
        }
        Set-Content (Join-Path $Project 'app/build/reports/lint-results-debug.xml') '<lint/>'
    }
    @{androidRequired=$RequiresAndroid;adb='Invoke-FakeLocalAdb'}
}
'@ | Set-Content (Join-Path $fixtureTools 'Verification-Preflight.psm1')
        'function Assert-EmulatorReady { @{model="test"} }' | Set-Content (Join-Path $fixtureTools 'Emulator-Readiness.psm1')
        @'
param($Project,$Head,$Branch,$PullRequestNumber,$OutputDirectory,$StartedUtc)
Set-Content (Join-Path $OutputDirectory 'sonar-receipt.json') "$Head $Branch $PullRequestNumber"
'@ | Set-Content (Join-Path $fixtureTools 'Save-SonarReceipt.ps1')
        Mock Get-Process { @{Path='Invoke-FakeLocalToolProcess'} }
        foreach ($case in $global:localGateCases | Where-Object { $_.mode -eq 'Full' -or !$_.requiresFull }) {
            $global:localGatePlan = New-FixturePlan $case
            $pr = if ($case.mode -eq 'Full') { 0 } else { 42 }
            $destination = Join-Path $TestDrive "execute-$($case.name)"
            & $fixtureRunner -Mode $case.mode -BaseSha ('b'*40) -Python Invoke-FakeLocalPython -OutputDirectory $destination -PullRequestNumber $pr -Serial 'emulator-5554'
            $doc = Get-Content (Join-Path $destination 'evidence.json') -Raw | ConvertFrom-Json
            @($doc.checks.name) | Should -Be $case.stages
            $global:localGateValidated | Should -Contain '--pr-number'
            $global:localGateValidated[([array]::IndexOf($global:localGateValidated,'--pr-number') + 1)] | Should -Be "$pr"
            foreach ($stage in $case.stages) {
                (Get-Content (Join-Path $destination "$stage.log") -Raw).Trim() | Should -Not -BeNullOrEmpty
            }
            if ($case.android -ne 'none') {
                $doc.files.'sonar-receipt.json' | Should -Match '^[a-f0-9]{64}$'
                $androidLog = Get-Content (Join-Path $destination 'android.log') -Raw
                if ($case.android -eq 'selected') {
                    $androidLog | Should -Match "-Suite FocusedAndroid -TestClass @\('ru.itoltec.swypetris.SmokeTest','ru.itoltec.swypetris.GameUiTest'\)"
                } else { $androidLog | Should -Match '-Suite Android' }
            }
        }
    }
    It 'rejects missing PR identity before tool suites or Gradle' {
        $global:localGatePlan = New-FixturePlan ($global:localGateCases | Where-Object name -eq 'selected')
        Mock Get-Process { throw 'Tool suite ran before preflight' }
        { & $runner -BaseSha ('b'*40) -Python Invoke-FakeLocalPython -OutputDirectory (Join-Path $TestDrive 'early-pr') } | Should -Throw '*PullRequestNumber*'
        Should -Invoke Get-Process -Times 0 -Exactly
    }
    It 'publishes evidence only after successful final validation' {
        $destination = Join-Path $TestDrive 'success'
        & $runner -BaseSha ('b'*40) -Python Invoke-FakeLocalPython -OutputDirectory $destination
        $doc = Get-Content (Join-Path $destination 'evidence.json') -Raw | ConvertFrom-Json
        $doc.result | Should -Be 'passed'
        $doc.checks.name | Should -Be 'whitespace'
        Test-Path (Join-Path $destination 'candidate.json') | Should -BeFalse
    }
    It 'fails without successful evidence when a command fails' {
        $global:localGateTestFail = $true
        $destination = Join-Path $TestDrive 'command-failure'
        { & $runner -BaseSha ('b'*40) -Python Invoke-FakeLocalPython -OutputDirectory $destination } | Should -Throw '*whitespace failed*'
        Test-Path (Join-Path $destination 'evidence.json') | Should -BeFalse
        (Get-Content (Join-Path $destination 'candidate.json') -Raw | ConvertFrom-Json).result | Should -Be 'failed'
    }
    It 'completes Windows tool checks without a Linux environment or report' {
        $global:localGatePlan = New-FixturePlan ($global:localGateCases | Where-Object name -eq 'tool')
        Mock Get-Process { @{Path='Invoke-FakeLocalToolProcess'} }
        $destination = Join-Path $TestDrive 'windows-tools'
        $previousInterpreter = $env:SWYPETRIS_TEST_PYTHON
        & $runner -BaseSha ('b'*40) -Python Invoke-FakeLocalPython -OutputDirectory $destination
        $env:SWYPETRIS_TEST_PYTHON | Should -BeExactly $previousInterpreter
        (Get-Content (Join-Path $destination 'pester.log') -Raw) | Should -Match 'Explicit test interpreter received'
        $doc = Get-Content (Join-Path $destination 'evidence.json') -Raw | ConvertFrom-Json
        $doc.platform | Should -Be 'Windows'
        $doc.result | Should -Be 'passed'
        @($doc.checks.name | Sort-Object) | Should -Be @('pester','python','whitespace')
        Test-Path (Join-Path $destination 'linux') | Should -BeFalse
    }
    It 'rejects a silent successful command before validating evidence' {
        $global:localGatePlan = New-FixturePlan ($global:localGateCases | Where-Object name -eq 'tool')
        Mock Get-Process { @{Path='Invoke-EmptyLocalToolProcess'} }
        $destination = Join-Path $TestDrive 'silent-pester'
        { & $runner -BaseSha ('b'*40) -Python Invoke-FakeLocalPython -OutputDirectory $destination } | Should -Throw '*pester failed*'
        $doc = Get-Content (Join-Path $destination 'candidate.json') -Raw | ConvertFrom-Json
        $doc.checks[-1].result | Should -Be 'failed'
        $global:localGateValidated | Should -BeNullOrEmpty
        Test-Path (Join-Path $destination 'evidence.json') | Should -BeFalse
    }
    It 'does not publish passing evidence after a final validation failure' {
        $global:localGateTestReject = $true
        $destination = Join-Path $TestDrive 'validation-failure'
        { & $runner -BaseSha ('b'*40) -Python Invoke-FakeLocalPython -OutputDirectory $destination } | Should -Throw '*evidence validation*'
        Test-Path (Join-Path $destination 'evidence.json') | Should -BeFalse
        (Get-Content (Join-Path $destination 'candidate.json') -Raw | ConvertFrom-Json).result | Should -Be 'failed'
    }
    It 'runs fresh and keeps a separate diagnostic for a missing or unreadable resume document' {
        $global:localGatePlan = New-FixturePlan ($global:localGateCases | Where-Object name -eq 'tool')
        Mock Get-Process { @{Path='Invoke-FakeLocalToolProcess'} }
        foreach ($kind in @('missing','empty','truncated','invalid-schema','invalid-files')) {
            $prior = New-Item -ItemType Directory -Path (Join-Path $TestDrive "prior-$kind")
            $source = Join-Path $prior 'candidate.json'
            $destination = Join-Path $TestDrive "fresh-$kind"
            switch ($kind) {
                'empty' { Set-Content $source '' -NoNewline }
                'truncated' { Set-Content $source '{"schema":' }
                'invalid-schema' { Set-Content $source '{"schema":2,"files":{"test":"bad"}}' }
                'invalid-files' { Set-Content $source '{"schema":1,"files":"not an object"}' }
            }
            $before = if (Test-Path $source) { (Get-FileHash $source).Hash }
            & $runner -BaseSha ('b'*40) -Python Invoke-FakeLocalPython -OutputDirectory $destination -ResumeFrom $source
            $evidence = Get-Content (Join-Path $destination 'evidence.json') -Raw | ConvertFrom-Json
            $evidence.checks.name | Should -Be $global:localGatePlan.stages
            $evidence.files.'resume-rejected.log' | Should -Match '^[a-f0-9]{64}$'
            $evidence.files.'resume-origin.json' | Should -BeNullOrEmpty
            $fingerprint = Get-Content (Join-Path $destination 'fingerprint.json') -Raw | ConvertFrom-Json -AsHashtable
            $fingerprint.Contains('reusableStages') | Should -BeFalse
            if ($before) { (Get-FileHash $source).Hash | Should -Be $before }
            else { Test-Path $source | Should -BeFalse }
        }
    }
    It 'rejects an overlapping output directory before writing into the interrupted run' {
        $prior = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'protected')
        $source = Join-Path $prior 'candidate.json'
        Set-Content $source '{"schema":1,"files":{"test":"bound"}}'
        foreach ($destination in @($prior.FullName,(Join-Path $prior 'child/../nested'))) {
            { & $runner -BaseSha ('b'*40) -Python Invoke-FakeLocalPython -OutputDirectory $destination -ResumeFrom $source } | Should -Throw '*separate*'
        }
        @(Get-ChildItem $prior -Force).Name | Should -Be 'candidate.json'
    }
    It 'rejects nonempty output instead of reusing stale artifacts' {
        $destination = Join-Path $TestDrive 'stale'
        $null = New-Item $destination -ItemType Directory
        Set-Content (Join-Path $destination 'old.xml') stale
        { & $runner -BaseSha ('b'*40) -Python Invoke-FakeLocalPython -OutputDirectory $destination } | Should -Throw '*must be empty*'
    }
}

Describe 'Quality checkpoint stage identity' {
    BeforeEach {
        $global:localGateSavedGlobals = @{}
        foreach ($variableName in @('project','OutputDirectory','resumeDirectory','resumeDocument','checkpointHashes',
            'checks','checkpointEnabled','Python','checkpointHelper','fingerprintPath','started','reusableStages')) {
            $previous = Get-Variable -Name $variableName -Scope Global -ErrorAction SilentlyContinue
            $global:localGateSavedGlobals[$variableName] = @{exists=($null -ne $previous);value=$previous.Value}
        }
    }
    AfterEach {
        if ((Get-Location).Path -eq $global:localGateProject) { Pop-Location }
        foreach ($saved in $global:localGateSavedGlobals.GetEnumerator()) {
            if ($saved.Value.exists) { Set-Variable -Name $saved.Key -Value $saved.Value.value -Scope Global }
            else { Remove-Variable -Name $saved.Key -Scope Global -ErrorAction SilentlyContinue }
        }
        Remove-Variable -Name localGateSavedGlobals -Scope Global
    }

    It 'reuses quality and passes its exact checkpoint hash to quality-reports' {
        Initialize-QualityCheckpointFixture
        $global:localGateExpectedReusedStage = 'quality'
        Invoke-Check -Name quality -Command Invoke-FakeQualityCommand -Arguments @()
        $global:localGateExpectedReusedStage = 'quality-reports'
        Invoke-Check -Name quality-reports -Command Invoke-FakeQualityCommand -Arguments @()

        $global:localGateCheckpointHashes['quality'] | Should -Be $global:localGateExpectedQualityDependency -ErrorAction Continue
        foreach ($reportPath in $global:localGateReportPaths) { $global:localGateCheckpointHashes.ContainsKey($reportPath) | Should -BeFalse -ErrorAction Continue }
        $global:localGateChecks[0].name | Should -Be 'quality' -ErrorAction Continue
        $global:localGateChecks[0].durationSeconds | Should -Be 17 -ErrorAction Continue
        $global:localGateChecks[0].reuse.origin | Should -Be 'prior'
        $global:localGateChecks[0].reuse.originalDurationSeconds | Should -Be 17
        $global:localGateChecks[0].reuse.validationSeconds | Should -Be 0.25
        $global:localGateChecks[0].log | Should -Be 'quality.log' -ErrorAction Continue
        $global:localGateCheckpointDependencies[1].quality | Should -Be $global:localGateExpectedQualityDependency -ErrorAction Continue
        $global:localGateCheckpointHashes['quality-reports'] | Should -Be ('f' * 64) -ErrorAction Continue
        $global:localGateChecks[1].name | Should -Be 'quality-reports' -ErrorAction Continue
        $global:localGateReuseCommandCount | Should -Be 2 -ErrorAction Continue
        $global:localGateQualityCommandCount | Should -Be 0 -ErrorAction Continue
    }

    It 'does not try to reuse stages excluded by the current policy' {
        Initialize-QualityCheckpointFixture
        $global:reusableStages = @('python')
        Invoke-Check -Name quality -Command Invoke-FakeQualityCommand -Arguments @()
        $global:localGateReuseCommandCount | Should -Be 0
        $global:localGateQualityCommandCount | Should -Be 1
    }
    It 'records an absent or empty bound hash and runs fresh' -ForEach @(@{Hash=$null},@{Hash=''}) {
        Initialize-QualityCheckpointFixture
        $key = 'checkpoints/quality/checkpoint.json'
        if ($null -eq $Hash) { $global:resumeDocument.files.Remove($key) }
        else { $global:resumeDocument.files[$key] = $Hash }
        Invoke-Check -Name quality -Command Invoke-FakeQualityCommand -Arguments @()
        $global:localGateQualityCommandCount | Should -Be 1
        Get-Content (Join-Path $global:localGateOutput 'checkpoint-inputs/quality/reuse-rejected.log') -Raw | Should -Match 'hash'
    }
    It 'runs fresh after a <kind> quality manifest without parsing it in PowerShell' -ForEach @(@{kind='missing'},@{kind='truncated'}) {
        Initialize-QualityCheckpointFixture -Missing:($kind -eq 'missing') -Truncated:($kind -eq 'truncated')
        Invoke-Check -Name quality -Command Invoke-FakeQualityCommand -Arguments @()
        $global:localGateQualityCommandCount | Should -Be 1
        $global:localGateReuseCommandCount | Should -Be 1
        Get-Content (Join-Path $global:localGateOutput 'checkpoint-inputs/quality/reuse-rejected.log') -Raw | Should -Match "$kind manifest"
        if ($kind -eq 'missing') { Test-Path $global:localGatePriorCheckpoint | Should -BeFalse }
        else { (Get-Content $global:localGatePriorCheckpoint -Raw).Trim() | Should -Be '{"files":' }
    }
    It 'stops after a rejected checkpoint and failing fresh quality command' {
        Initialize-QualityCheckpointFixture -Truncated
        $global:localGateQualityExitCode = 1
        { Invoke-Check -Name quality -Command Invoke-FakeQualityCommand -Arguments @() } | Should -Throw '*quality failed*'
        $global:localGateRecordedCheck.result | Should -Be 'failed'
        $global:localGateQualityCommandCount | Should -Be 1
    }
    It 'reruns quality under its own identity when live report bytes mismatch and rejects stale dependents' {
        Initialize-QualityCheckpointFixture -Mismatch
        Invoke-Check -Name quality -Command Invoke-FakeQualityCommand -Arguments @()

        $global:localGateReuseCommandCount | Should -Be 1
        Get-Content (Join-Path $global:localGateOutput 'checkpoint-inputs/quality/reuse-rejected.log') -Raw | Should -Match 'live APK mismatch'
        $global:localGateQualityCommandCount | Should -Be 1
        $global:localGateRecordedStage | Should -Be 'quality'
        $global:localGateRecordedStore | Should -Be (Join-Path $global:localGateOutput 'checkpoints/quality')
        $global:localGateRecordedCheck.name | Should -Be 'quality'
        $global:localGateChecks[0].name | Should -Be 'quality'
        $global:localGateChecks[0].log | Should -Be 'quality.log'
        $global:localGateCheckpointHashes['quality'] | Should -Be $global:localGateRecordedHash
        foreach ($reportPath in $global:localGateReportPaths) { $global:localGateCheckpointHashes.ContainsKey($reportPath) | Should -BeFalse }
        Test-Path (Join-Path $global:localGateOutput 'app/build/reports/lint-results-debug.xml') | Should -BeTrue
        Test-Path (Join-Path $global:localGateOutput 'app/build/outputs/apk') | Should -BeTrue
        $global:localGateExpectedReusedStage = 'quality-reports'
        $global:localGateRejectReason = $null
        Invoke-Check -Name quality-reports -Command Invoke-FakeQualityCommand -Arguments @()
        $global:localGateCheckpointDependencies[1].quality | Should -Be $global:localGateRecordedHash
        $global:localGateRecordedStage | Should -Be 'quality-reports'
        $global:localGateQualityCommandCount | Should -Be 2
        Get-Content (Join-Path $global:localGateOutput 'checkpoint-inputs/quality-reports/reuse-rejected.log') -Raw | Should -Match 'stale dependency'
    }
}
