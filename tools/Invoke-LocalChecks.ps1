<# Local-only verification. Evidence is created only for a clean commit; no dispatch fallback. #>
[CmdletBinding()]
param(
    [ValidateSet('PR','Full')][string]$Mode = 'PR',
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string]$BaseSha,
    [string]$Python = 'python', [string]$JavaHome, [string]$Serial,
    [ValidateRange(1,64)][int]$MaxWorkers = 4,
    [string]$OutputDirectory,
    [int]$PullRequestNumber, [string]$BaseBranch = 'main',
    [string]$SdkDirectory, [switch]$EnableCheckpoints, [string]$ResumeFrom,
    [switch]$Preview
)
$ErrorActionPreference = 'Stop'
if (!$IsWindows) { throw 'Mandatory verification runs on Windows. Unix checks are optional and do not authorize merges.' }
$project = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (!$Preview) {
    if (!$OutputDirectory) { $OutputDirectory = Join-Path $project ('app/build/verification/local-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff')) }
    if ($ResumeFrom) {
        # Check before creating even a preflight file. An empty child of the source
        # run would otherwise change its inventory while it is being validated.
        $resumePath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ResumeFrom)
        $resumeDirectory = [IO.Path]::GetDirectoryName($resumePath)
        $OutputDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
        $sourceRoot = $resumeDirectory.TrimEnd('\') + '\'
        $targetRoot = $OutputDirectory.TrimEnd('\') + '\'
        if ($sourceRoot.StartsWith($targetRoot, [StringComparison]::OrdinalIgnoreCase) -or
            $targetRoot.StartsWith($sourceRoot, [StringComparison]::OrdinalIgnoreCase)) {
            throw 'Resume requires separate, non-nested source and output directories.'
        }
        foreach ($root in @($sourceRoot,$targetRoot)) {
            for ($dir = [IO.DirectoryInfo]::new($root); $dir; $dir = $dir.Parent) {
                if ($dir.Exists -and ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw 'Resume requires separate source and output directories without directory links.'
                }
            }
        }
    }
    if ((Test-Path -LiteralPath $OutputDirectory) -and @(Get-ChildItem -LiteralPath $OutputDirectory -Force).Count) { throw 'Output directory must be empty.' }
    $null = New-Item -ItemType Directory -Path $OutputDirectory -Force
    $OutputDirectory = (Resolve-Path -LiteralPath $OutputDirectory).Path
}
$preflightTimer = [Diagnostics.Stopwatch]::StartNew()
$checks = [System.Collections.Generic.List[object]]::new()
$started = [datetime]::UtcNow
try {
    $pythonVersion = & $Python -c 'import sys; assert sys.version_info >= (3, 10); print(sys.version.split()[0])'
    if ($LASTEXITCODE -ne 0) { throw 'Python 3.10 or newer is required; Windows Store aliases are not interpreters.' }
    $headSha = (& git -C $project rev-parse HEAD).Trim()
    if ($LASTEXITCODE -ne 0) { throw 'Cannot resolve HEAD.' }
    $helper = Join-Path $PSScriptRoot 'ci/local_verification.py'
    $planJson = & $Python -B $helper plan --root $project --head $headSha --base $BaseSha --mode $Mode
    if ($LASTEXITCODE -ne 0) { throw 'Cannot select checks for a clean commit.' }
    $plan = $planJson | ConvertFrom-Json -Depth 100
    $selection = $plan.selection
    if ($plan.schema -ne 1 -or $plan.purpose -cne $Mode -or $plan.requiresFull -isnot [bool] -or
        $selection.mode -cnotin @('none','selected','full') -or $plan.requiresFull -ne ($selection.mode -ceq 'full') -or
        ($Mode -eq 'Full' -and !$plan.requiresFull) -or $plan.stages -isnot [array] -or $plan.stages[0] -cne 'whitespace' -or
        @($plan.stages | Select-Object -Unique).Count -ne $plan.stages.Count) {
        throw 'Invalid verification plan or stage list.'
    }
    if ($Preview) { return $plan }
    if ($Mode -eq 'PR' -and $plan.requiresFull) { throw 'These changes require -Mode Full. Retain the PR number for PR analysis.' }
    Import-Module (Join-Path $PSScriptRoot 'Verification-Preflight.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot 'Emulator-Readiness.psm1') -Force
    if ($selection.mode -ne 'none') {
        $identity = Assert-VerificationAnalysisIdentity -Project $project -Mode $Mode -Head $headSha -Base $BaseSha -PullRequestNumber $PullRequestNumber -BaseBranch $BaseBranch
    }
    $environment = Resolve-VerificationEnvironment -Project $project -RequiresAndroid ($selection.mode -ne 'none') -JavaHome $JavaHome -SdkDirectory $SdkDirectory
    if ($environment.androidRequired) {
        $JavaHome = $environment.javaHome
        $adb = $environment.adb
        $device = Assert-EmulatorReady -AdbCommand $adb -Serial $Serial -TimeoutSeconds 120
    }
    @{result='passed';durationSeconds=$preflightTimer.Elapsed.TotalSeconds;python=$pythonVersion;environment=$environment;analysis=$identity;device=$device} | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $OutputDirectory 'preflight.json') -Encoding utf8
} catch {
    if ($Preview) { throw }
    $original = $_
    @{result='failed';reason=$_.Exception.Message;durationSeconds=$preflightTimer.Elapsed.TotalSeconds} | ConvertTo-Json | Set-Content (Join-Path $OutputDirectory 'preflight.json') -Encoding utf8
    if ($adb -and $Serial -match '^emulator-\d+$') {
        try { & (Join-Path $PSScriptRoot 'release/Save-EmulatorDiagnostics.ps1') -Serial $Serial -SdkDirectory $environment.sdkDirectory }
        catch { Write-Warning 'Diagnostic capture failed; retaining original preflight failure.' }
    }
    throw $original
}
function Invoke-Check([string]$Name, [string]$Command, [string[]]$Arguments) {
    $dependencies = @{}
    foreach ($dependency in @(switch ($Name) {
        'quality-reports' { 'quality' }
        'sonar' { 'quality'; 'quality-reports' }
        'install-debug' { 'quality' }
        'launcher-smoke' { 'install-debug' }
        'android' { 'quality'; 'launcher-smoke' }
    })) { $dependencies[$dependency] = $checkpointHashes[$dependency] }
    if ($checkpointEnabled) {
        $inputs = Join-Path $OutputDirectory "checkpoint-inputs/$Name"
        $null = New-Item -ItemType Directory -Force $inputs
        $dependencies | ConvertTo-Json | Set-Content (Join-Path $inputs 'dependencies.json') -Encoding utf8
        $previousCheckpoint = "checkpoints/$Name/checkpoint.json"
        if ($resumeDocument -and $Name -cin $reusableStages) {
            $rejection = Join-Path $inputs 'reuse-rejected.log'
            $boundHash = $resumeDocument.files[$previousCheckpoint]
            if ($boundHash -isnot [string] -or $boundHash -cnotmatch '^[a-f0-9]{64}$') {
                Set-Content -LiteralPath $rejection -Value "Missing or invalid bound checkpoint hash for $Name."
            } else {
                $reuse = & $Python $checkpointHelper reuse --root $project --stage $Name --checkpoint (Join-Path $resumeDirectory $previousCheckpoint) --checkpoint-sha256 $boundHash --fingerprint $fingerprintPath --destination $OutputDirectory --dependencies (Join-Path $inputs 'dependencies.json') 2> $rejection
                if ($LASTEXITCODE -eq 0) {
                    $reused = $reuse | ConvertFrom-Json -AsHashtable
                    $checks.Add($reused)
                    $checkpointHashes[$Name] = $boundHash
                    Write-Host "Reused $Name (original duration $($reused.durationSeconds)s, validation $($reused.reuse.validationSeconds)s)."
                    return
                }
                if (!(Select-String -LiteralPath $rejection -Pattern '\S' -Quiet)) {
                    Set-Content -LiteralPath $rejection -Value "Checkpoint validation exited with code $LASTEXITCODE for $Name."
                }
            }
            Write-Host "Checkpoint $Name is ineligible; running required stage (reason retained)."
        }
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $logName = "$Name.log"
    $logPath = Join-Path $OutputDirectory $logName
    & $Command @Arguments *> $logPath
    $code = $LASTEXITCODE
    if ($code -eq 0 -and $Name -in @('whitespace','source-inventory')) {
        Add-Content -LiteralPath $logPath -Value "$Name passed for $BaseSha..$headSha"
    }
    if ($code -eq 0 -and !(Select-String -LiteralPath $logPath -Pattern '\S' -Quiet)) {
        Add-Content -LiteralPath $logPath -Value "Missing output from $Name despite exit code zero."
        $code = 1
    }
    if ($code -eq 0 -and $Name -eq 'sonar') {
        & (Join-Path $PSScriptRoot 'Save-SonarReceipt.ps1') -Project $project -Head $headSha -Branch $identity.branch -PullRequestNumber $PullRequestNumber -OutputDirectory $OutputDirectory -StartedUtc $started
    }
    $check = @{name=$Name; result=$(if ($code -eq 0) {'passed'} else {'failed'}); durationSeconds=$timer.Elapsed.TotalSeconds; log=$logName}
    $checks.Add($check)
    $reports = @($logName)
    if ($code -eq 0 -and $Name -eq 'quality') {
        foreach ($relative in @('app/build/test-results/testDebugUnitTest','app/build/reports/jacoco','app/build/reports/detekt','app/build/outputs/apk')) {
            $destination = Join-Path $OutputDirectory $relative
            $null = New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force
            Copy-Item -LiteralPath (Join-Path $project $relative) -Destination $destination -Recurse
        }
        Copy-Item app/build/reports/lint-results-debug.xml (Join-Path $OutputDirectory 'app/build/reports/lint-results-debug.xml')
        $reports += @(Get-ChildItem (Join-Path $OutputDirectory 'app/build') -Recurse -File | ForEach-Object { [IO.Path]::GetRelativePath($OutputDirectory,$_.FullName).Replace('\','/') })
    }
    if ($code -eq 0 -and $Name -eq 'android') {
        $android = Join-Path $project 'app/build/outputs/androidTest-results/connected/debug'
        $null = New-Item -ItemType Directory -Path (Join-Path $OutputDirectory 'android') -Force
        Get-ChildItem $android -Recurse -Filter 'TEST-*.xml' | Where-Object LastWriteTimeUtc -ge $started.AddSeconds(-5) | ForEach-Object { Copy-Item $_.FullName (Join-Path $OutputDirectory 'android') }
        $reports += @(Get-ChildItem (Join-Path $OutputDirectory 'android') -File | ForEach-Object { 'android/'+$_.Name })
    }
    if ($checkpointEnabled) {
        $check | ConvertTo-Json | Set-Content (Join-Path $inputs 'check.json') -Encoding utf8
        ConvertTo-Json -InputObject @($reports) | Set-Content (Join-Path $inputs 'files.json') -Encoding utf8
        $snapshot = & $Python $checkpointHelper record --store (Join-Path $OutputDirectory "checkpoints/$Name") --fingerprint $fingerprintPath --stage $Name --check (Join-Path $inputs 'check.json') --reports $OutputDirectory --files (Join-Path $inputs 'files.json') --dependencies (Join-Path $inputs 'dependencies.json')
        if ($LASTEXITCODE -ne 0) { throw "Cannot preserve checkpoint for $Name." }
        $checkpointHashes[$Name] = ($snapshot | ConvertFrom-Json).checkpointSha256
    }
    if ($Name -eq 'install-debug' -and $code -ne 0 -and (Get-Content (Join-Path $OutputDirectory $logName) -Raw) -match 'INSTALL_FAILED_UPDATE_INCOMPATIBLE') {
        throw "Swypetris signing mismatch on $Serial. Installation diagnostics saved in $OutputDirectory/$logName. Use a fresh owned emulator or explicitly remove only Swypetris from that emulator before rerunning."
    }
    if ($code -ne 0) { throw "Check $Name failed; see $OutputDirectory/$logName" }
}
$oldJava = $env:JAVA_HOME
$oldSerial = $env:ANDROID_SERIAL
$oldSdk = $env:ANDROID_HOME
$oldSdkRoot = $env:ANDROID_SDK_ROOT
$result = 'failed'
$checkpointEnabled = $EnableCheckpoints -or [bool]$ResumeFrom
$checkpointHashes = @{}
$checkpointHelper = Join-Path $PSScriptRoot 'ci/verification_checkpoint.py'
if ($checkpointEnabled) {
    $runtime = @{python="$pythonVersion";powershell=$PSVersionTable.PSVersion.ToString()}
    if ($environment.androidRequired) {
        $runtime.java=$environment.javaVersion; $runtime.adb=(Get-FileHash $adb -Algorithm SHA256).Hash.ToLowerInvariant()
        $runtime.sdkApi=@{platform=$environment.platform;path=$environment.sdkDirectory;platformHash=(Get-FileHash (Join-Path $environment.sdkDirectory "platforms/$($environment.platform)/android.jar") -Algorithm SHA256).Hash.ToLowerInvariant()}
        $runtime.device=@{serial=$Serial;model=$device.model;api=$device.api;build=$device.buildFingerprint}
        $runtime.sonar=@{organization=$env:SONAR_ORGANIZATION;project=$env:SONAR_PROJECT_KEY;pr=$PullRequestNumber;branch=$identity.branch}; $runtime.maxWorkers=$MaxWorkers
    }
    $runtimePath = Join-Path $OutputDirectory 'runtime.json'
    $runtime | ConvertTo-Json -Depth 8 | Set-Content $runtimePath -Encoding utf8
    $fingerprintPath = Join-Path $OutputDirectory 'fingerprint.json'
    $fingerprint = & $Python $checkpointHelper fingerprint --root $project --head $headSha --base $BaseSha --mode $Mode --runtime $runtimePath
    if ($LASTEXITCODE -ne 0) { throw 'Cannot fingerprint checkpoint inputs.' }
    $identityFields = $fingerprint | ConvertFrom-Json -AsHashtable
    $reusableStages = $identityFields.reusableStages
    if ($reusableStages -isnot [array]) { throw 'Checkpoint policy missing from fingerprint response.' }
    $identityFields.Remove('reusableStages')
    $identityFields | ConvertTo-Json -Depth 100 | Set-Content $fingerprintPath -Encoding utf8
    $resumeDocument = $null
    if ($ResumeFrom) {
        try {
            $source = Get-Item -LiteralPath $resumePath -Force
            if ($source.PSIsContainer -or ($source.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw 'Expected a regular candidate or evidence file.'
            }
            $bytes = [IO.File]::ReadAllBytes($resumePath)
            $json = [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xfeff)
            $document = ConvertFrom-Json -InputObject $json -AsHashtable -NoEnumerate
            if ($document -isnot [System.Collections.IDictionary] -or $document.schema -ne 1 -or
                $document.files -isnot [System.Collections.IDictionary]) {
                throw 'Expected a schema-one candidate or evidence document with bound hashes.'
            }
            $resumeDocument = $document
        } catch {
            Set-Content -LiteralPath (Join-Path $OutputDirectory 'resume-rejected.log') -Value $_.Exception.Message
            Write-Host 'Resume document rejected. Running all required stages fresh.'
        }
        if ($resumeDocument) {
            [IO.File]::WriteAllBytes((Join-Path $OutputDirectory 'resume-origin.json'), $bytes)
        }
    }
}
Push-Location $project
try {
    if ($JavaHome) { $env:JAVA_HOME = $JavaHome }
    if ($environment.androidRequired) { $env:ANDROID_HOME = $environment.sdkDirectory; $env:ANDROID_SDK_ROOT = $environment.sdkDirectory }
    if ($Serial) { $env:ANDROID_SERIAL = $Serial }
    $gradle = Join-Path $project 'gradlew.bat'
    $common = @('--build-cache','--console=plain',"--max-workers=$MaxWorkers")
    switch -CaseSensitive ($plan.stages) {
        'whitespace' { Invoke-Check $_ 'git' @('diff','--check',"$BaseSha..$headSha") }
        'source-inventory' { Invoke-Check $_ $Python @($helper,'source-inventory','--root',$project,'--head',$headSha,'--base',$BaseSha,'--mode',$Mode) }
        'python' { Invoke-Check $_ $Python @('tools/ci/run_local_tool_tests.py') }
        'pester' {
            # Contribution fixtures validate original reports with the same checked
            # interpreter, even when python on PATH resolves to a Store alias.
            $previousTestPython = $env:SWYPETRIS_TEST_PYTHON
            try {
                $env:SWYPETRIS_TEST_PYTHON = $Python
                Invoke-Check $_ (Get-Process -Id $PID).Path @('-NoProfile','-File',(Join-Path $PSScriptRoot 'Invoke-LocalToolTests.ps1'))
            } finally { $env:SWYPETRIS_TEST_PYTHON = $previousTestPython }
        }
        'quality' { Invoke-Check $_ $gradle (@(':app:assembleDebug',':app:assembleDebugAndroidTest',':app:lintDebug',':app:detekt',':app:test',':app:jacocoDebugUnitTestReport') + $common) }
        'quality-reports' { Invoke-Check $_ $Python @('tools/ci/verify_quality_results.py') }
        'sonar' {
            $sonar = @('sonar','-Dsonar.qualitygate.wait=true',"-Dsonar.scm.revision=$headSha")
            if ($PullRequestNumber -gt 0) {
                $sonar += @("-Dsonar.pullrequest.key=$PullRequestNumber","-Dsonar.pullrequest.branch=$($identity.branch)","-Dsonar.pullrequest.base=$BaseBranch")
            } else {
                $sonar += '-Dsonar.branch.name=main'
            }
            Invoke-Check $_ $gradle ($sonar + $common)
        }
        'install-debug' {
            $null = Assert-EmulatorReady -AdbCommand $adb -Serial $Serial -TimeoutSeconds 120
            Invoke-Check $_ $adb @('-s',$Serial,'install','-r','app/build/outputs/apk/debug/app-debug.apk')
        }
        'launcher-smoke' {
            Invoke-Check $_ $adb @('-s',$Serial,'shell','monkey','-p','ru.itoltec.swypetris','-c','android.intent.category.LAUNCHER','1')
            if ((Get-Content (Join-Path $OutputDirectory 'launcher-smoke.log') -Raw) -notmatch '(?m)^Events injected: 1\s*$') { throw 'Launcher smoke output incomplete.' }
        }
        'android' {
            $deviceArgs = @('-NoProfile','-File',(Join-Path $PSScriptRoot 'Verify-Tests.ps1'),'-Serial',$Serial,'-MaxWorkers',"$MaxWorkers")
            if ($JavaHome) { $deviceArgs += @('-JavaHome',$JavaHome) }
            if ($selection.mode -eq 'full') { $deviceArgs += @('-Suite','Android') }
            else {
                # Invoke through -Command so PowerShell binds the class array, not one comma-containing class.
                $classLiteral = ($selection.android.Split(',') | ForEach-Object { "'$_'" }) -join ','
                $escapedScript = (Join-Path $PSScriptRoot 'Verify-Tests.ps1').Replace("'","''")
                $deviceArgs = @('-NoProfile','-Command',"& '$escapedScript' -Suite FocusedAndroid -TestClass @($classLiteral) -Serial '$Serial' -MaxWorkers $MaxWorkers")
            }
            $null = Assert-EmulatorReady -AdbCommand $adb -Serial $Serial -TimeoutSeconds 120
            Invoke-Check $_ (Get-Process -Id $PID).Path $deviceArgs
        }
        default { throw "Unknown verification stage: $_" }
    }
    $result = 'passed'
} catch {
    $failureReason = $_.Exception.Message
    $original = $_
    if ($environment.androidRequired) {
        try { & (Join-Path $PSScriptRoot 'release/Save-EmulatorDiagnostics.ps1') -Serial $Serial -SdkDirectory $environment.sdkDirectory }
        catch { Write-Warning 'Diagnostic capture failed; retaining original verification failure.' }
    }
    throw $original
} finally {
    Pop-Location
    $env:JAVA_HOME = $oldJava
    $env:ANDROID_SERIAL = $oldSerial
    $env:ANDROID_HOME = $oldSdk
    $env:ANDROID_SDK_ROOT = $oldSdkRoot
    $files = @{}
    Get-ChildItem $OutputDirectory -Recurse -File | Where-Object Name -ne 'evidence.json' | ForEach-Object {
        $files[[IO.Path]::GetRelativePath($OutputDirectory,$_.FullName).Replace('\','/')] = (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    $evidence = Join-Path $OutputDirectory 'candidate.json'
    @{schema=1; head=$headSha; base=$BaseSha; mode=$Mode; selection=$selection; result=$result; checks=@($checks.ToArray()); files=$files; platform='Windows'; startedUtc=$started.ToString('o');failureReason=$failureReason} | ConvertTo-Json -Depth 12 | Set-Content $evidence -Encoding utf8
    Write-Host "Evidence: $evidence"
}
$validation = @($helper,'validate','--root',$project,'--head',$headSha,'--base',$BaseSha,'--evidence',$evidence,'--pr-number',"$PullRequestNumber")
& $Python @validation
if ($LASTEXITCODE -ne 0) {
    $failed = Get-Content $evidence -Raw | ConvertFrom-Json
    $failed.result = 'failed'
    $failed | ConvertTo-Json -Depth 12 | Set-Content $evidence -Encoding utf8
    throw 'Completed run failed evidence validation.'
}
Move-Item -LiteralPath $evidence -Destination (Join-Path $OutputDirectory 'evidence.json')
Write-Host "Validated evidence: $OutputDirectory/evidence.json"
