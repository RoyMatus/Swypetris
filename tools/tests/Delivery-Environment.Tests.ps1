BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../Verification.psm1') -Force
    . (Join-Path $PSScriptRoot '../release/Release-Verification.ps1')
}
Describe 'Explicit signing Java environment' {
    It 'rejects a missing JDK before invoking signing tools' {
        { Resolve-ReleaseJavaHome (Join-Path $TestDrive 'missing') } | Should -Throw '*Windows JDK*'
    }
    It 'passes explicit Java to apksigner and restores the previous environment (<Failure>, <Previous>)' -ForEach @(
        @{ Failure=$false; Previous=$null }, @{ Failure=$true; Previous=$null },
        @{ Failure=$false; Previous='previous-jdk' }, @{ Failure=$true; Previous='previous-jdk' }
    ) -Skip:(!$IsWindows) {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $bin = Join-Path $root 'bin'
        New-Item -ItemType Directory $bin -Force | Out-Null
        Set-Content (Join-Path $bin 'java.exe') 'fixture'
        $digest = 'ab' * 32
        Set-Content (Join-Path $bin 'keytool.cmd') "@echo off`r`necho SHA256: $digest`r`nexit /b 0"
        Set-Content (Join-Path $root 'apksigner.bat') @"
@echo off
if not "%JAVA_HOME%"=="$root" exit /b 8
echo Signer #1 certificate SHA-256 digest: $digest
exit /b $(if ($Failure) { 7 } else { 0 })
"@
        # Only replace the executable extension in this isolated test copy.
        $source = Get-Content (Join-Path $PSScriptRoot '../release/Release-Verification.ps1') -Raw
        . ([scriptblock]::Create($source.Replace('keytool.exe', 'keytool.cmd')))
        $before = $env:JAVA_HOME
        try {
            if ($null -eq $Previous) { Remove-Item Env:JAVA_HOME -ErrorAction SilentlyContinue }
            else { $env:JAVA_HOME = $Previous }
            if ($Failure) {
                { Assert-ReleaseSignature 'fixture.apk' app $root $root $root } | Should -Throw '*APK signature verification failed*'
            } else {
                Assert-ReleaseSignature 'fixture.apk' app $root $root $root | Should -Be $digest
            }
            $env:JAVA_HOME | Should -Be $Previous
        } finally { [Environment]::SetEnvironmentVariable('JAVA_HOME', $before, 'Process') }
    }
}
Describe 'Checked Git execution' {
    BeforeAll {
        # Other suites load fixture copies named Verification. Give only our
        # launcher a distinct module identity so Pester never mocks a sibling.
        $launcher = Join-Path $TestDrive 'DeliveryGit.psm1'
        Copy-Item -LiteralPath "$PSScriptRoot/../Verification.psm1" -Destination $launcher
        Import-Module $launcher -Function Invoke-CheckedGit -Prefix Delivery -Force
    }
    AfterAll { Remove-Module DeliveryGit }
    It 'chooses the first application once and preserves arguments with spaces' {
        $git = (Get-Command git -CommandType Application -All)[0].Source
        $folder = Join-Path $TestDrive 'two applications'
        $null = New-Item -ItemType Directory -Path $folder
        $second = Join-Path $folder (Split-Path $git -Leaf)
        Set-Content -LiteralPath $second 'not executable'
        Mock Get-Command -ModuleName DeliveryGit -ParameterFilter { $Name -eq 'git' } {
            [pscustomobject]@{Source=$git}
            [pscustomobject]@{Source=$second}
        }
        Invoke-DeliveryCheckedGit $folder @('-c','test.message=with spaces','config','--get','test.message') | Should -BeExactly 'with spaces'
        Should -Invoke Get-Command -ModuleName DeliveryGit -Exactly -Times 1 -ParameterFilter { $Name -eq 'git' }
    }
    It 'reports missing Git separately from an exit or timeout' {
        Mock Get-Command -ModuleName DeliveryGit -ParameterFilter { $Name -eq 'git' } { }
        { Invoke-DeliveryCheckedGit $TestDrive @('--version') } | Should -Throw '*Git application not found*'
    }
    It 'identifies unavailable Python before starting GitHub or signing checks' {
        { & "$PSScriptRoot/../release/Test-DeliveryEnvironment.ps1" -JavaHome $TestDrive -Python (Join-Path $TestDrive 'absent-python') } |
            Should -Throw '*Python application not found*'
    }
    It 'does not launch a Store placeholder' -Skip:(!$IsWindows) {
        $folder = Join-Path $TestDrive 'Microsoft/WindowsApps'
        $null = New-Item -ItemType Directory $folder -Force
        $aliasPath = Join-Path $folder 'python.exe'
        Set-Content $aliasPath ''
        { & "$PSScriptRoot/../release/Test-DeliveryEnvironment.ps1" -JavaHome $TestDrive -Python $aliasPath } |
            Should -Throw '*Windows Store alias*'
    }
    It 'returns successful output and rejects nonzero results' {
        Invoke-CheckedGit $TestDrive @('--version') | Should -Match '^git version '
        { Invoke-CheckedGit $TestDrive @('not-a-real-git-command') } | Should -Throw '*exit*'
    }
    It 'terminates a stalled owned process without retrying it' {
        $hook = Join-Path $TestDrive 'slow.ps1'
        Set-Content $hook 'Start-Sleep -Seconds 30'
        $command = '!pwsh -NoProfile -File "' + $hook.Replace('\','/') + '"'
        $watch = [Diagnostics.Stopwatch]::StartNew()
        { Invoke-CheckedGit $TestDrive @('-c', "alias.slow=$command", 'slow') -TimeoutSeconds 1 } | Should -Throw '*timed out*'
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 10
    }
}
