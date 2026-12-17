BeforeAll {
    $project = Join-Path $TestDrive 'readback'
    $releaseTools = Join-Path $project 'tools/release'
    $sdk = Join-Path $project 'sdk'
    $sdkTools = Join-Path $sdk 'build-tools/1.2.3'
    $source = Join-Path $project 'assets'
    $api = Join-Path $project 'tools/GitHub-Api.psm1'
    $verify = Join-Path $releaseTools 'Verify-PublishedRelease.ps1'
    $androidHome = [Environment]::GetEnvironmentVariable('ANDROID_HOME','Process')
    $lastNativeExit = $global:LASTEXITCODE
    New-Item -ItemType Directory -Force -Path $releaseTools,$sdkTools,$source,(Join-Path $project 'bin') | Out-Null
    Copy-Item (Join-Path $PSScriptRoot '../release/*.ps1') $releaseTools
    . (Join-Path $releaseTools 'Local-Release.ps1')
    # Substitute only external boundaries in this disposable checkout.
    (Get-Content $verify -Raw).Replace('aapt.exe','aapt.ps1') | Set-Content $verify
    Set-Content (Join-Path $project 'bin/java.exe') 'JDK fixture'
    Set-Content (Join-Path $sdkTools 'aapt.ps1') @'
$global:LASTEXITCODE = 0
"package: name='ru.itoltec.swypetris' versionCode='42' versionName='1.2.3'"
'@
    Add-Content (Join-Path $releaseTools 'Release-Verification.ps1') @'
function Assert-ReleaseSignature { param($Artifact,$Role,$Project,$JavaHome,$BuildTools) 'c' * 64 }
'@
    Set-Content $api @'
function New-GitHubClient { param($Repository) @{Repository=$Repository} }
function Invoke-GitHubRest {
    param($Client,$Method,$Path)
    if ($Method -ne 'Get') { throw 'Unexpected write' }
    switch ($Path) {
        'releases/tags/v1.2.3' { Get-Content "$PSScriptRoot/../release.json" -Raw | ConvertFrom-Json }
        'git/ref/tags/v1.2.3' { @{object=@{type='commit';sha=('a' * 40)}} }
        default { throw 'Unexpected request' }
    }
}
function Invoke-WebRequest {
    [CmdletBinding()]
    param([string]$Uri,$OutFile,$ConnectionTimeoutSeconds,$OperationTimeoutSeconds)
    $name = [IO.Path]::GetFileName($OutFile)
    if ($Uri -cne "https://github.com/RoyMatus/Swypetris/releases/download/v1.2.3/$name") { throw 'Unexpected URL' }
    Add-Content "$PSScriptRoot/../downloads.txt" $name
    Copy-Item -LiteralPath "$PSScriptRoot/../assets/$name" -Destination $OutFile
}
'@
    $env:ANDROID_HOME = $sdk
    function Invoke-ReadbackFixture {
        param([switch]$Legacy, [switch]$Extra, [switch]$Corrupt, [object]$PrivateProof)
        if ($Legacy) {
            $receipt | ConvertTo-Json -Depth 10 | Set-Content "$source/local-release-provenance.json"
        } else {
            [IO.File]::WriteAllBytes("$source/local-release-provenance.json", (ConvertTo-PublicReleaseBytes -Proof $receipt))
        }
        $assets = foreach ($name in 'Swypetris.apk','update.json','SHA256SUMS.txt','local-release-provenance.json') {
            $entry = Get-LocalReleaseArtifact "$source/$name"
            @{name=$name;size=$entry.size;digest="sha256:$($entry.sha256)"
              browser_download_url="https://github.com/RoyMatus/Swypetris/releases/download/v1.2.3/$name"}
        }
        if ($Extra) { $assets += @{name='private.json'} }
        if ($Corrupt) { $assets[3].digest = 'sha256:' + ('0' * 64) }
        @{tag_name='v1.2.3';draft=$false;prerelease=$false;assets=$assets} |
            ConvertTo-Json -Depth 6 | Set-Content "$project/release.json"
        Set-Content "$project/downloads.txt" '' -NoNewline
        $options = @{}
        if ($PrivateProof) { $options.PrivateProof = $PrivateProof }
        $null = & $verify -Tag v1.2.3 -JavaHome $project -LocalProvenance @options
        $summary = Get-ChildItem "$project/app/build/verification/published-*/summary.json" |
            Sort-Object FullName -Descending | Select-Object -First 1
        Get-Content -LiteralPath $summary.FullName -Raw
    }
}
AfterAll {
    Get-Module -All | Where-Object Path -EQ $api | Remove-Module -Force
    [Environment]::SetEnvironmentVariable('ANDROID_HOME',$androidHome,'Process')
    $global:LASTEXITCODE = $lastNativeExit
}

Describe 'Anonymous release readback' {
    BeforeEach {
        Set-Content "$source/Swypetris.apk" 'fixture'
        Set-Content "$source/Swypetris-1.2.3.aab" 'bundle'
        $digest = (Get-LocalReleaseArtifact "$source/Swypetris.apk").sha256
        @{versionCode=42;versionName='1.2.3';sha256=$digest} | ConvertTo-Json | Set-Content "$source/update.json"
        $metadataDigest = (Get-LocalReleaseArtifact "$source/update.json").sha256
        @("$digest  Swypetris.apk","$metadataDigest  update.json") | Set-Content "$source/SHA256SUMS.txt"
        $receipt = @{
            schema=1; kind='swypetris-local-release'; repository='RoyMatus/Swypetris'; result='passed'
            commit=('a' * 40); version='1.2.3'; regressionSha256=('b' * 64)
            certificates=@{app=('c' * 64);upload=('d' * 64)}
            artifacts=@(foreach ($name in 'Swypetris.apk','Swypetris-1.2.3.aab','update.json','SHA256SUMS.txt') {
                Get-LocalReleaseArtifact "$source/$name"
            })
            smoke=@{result='passed';serial='emulator-5560';model='fixture-model';files=@(
                @{name='observations.json';size=1;sha256=('e' * 64)},
                @{name='logcat.txt';size=1;sha256=('e' * 64)}
            )}
        }
    }
    It 'validates historical local proof without copying diagnostics to the summary' {
        $summary = Invoke-ReadbackFixture -Legacy
        ($summary | ConvertFrom-Json).result | Should -Be 'passed'
        $summary | Should -Not -Match 'fixture-model|emulator-5560|logcat|observations'
    }
    It 'rejects a wrong public digest before accepting a historical signature' {
        { Invoke-ReadbackFixture -Legacy -Corrupt } | Should -Throw '*size/API digest mismatch*'
    }
    It 'rejects a substituted historical certificate' {
        $receipt.certificates.app = 'f' * 64
        { Invoke-ReadbackFixture -Legacy } | Should -Throw '*certificate differs*'
    }
    Context 'Version 2' {
        BeforeEach {
            $receipt.gate = 'Full'
            $receipt.package = 'ru.itoltec.swypetris'
            $receipt.versionCode = 42
            $receipt.buildSha256 = 'f' * 64
        }
        It 'checks all four anonymous downloads against the original private receipt' {
            $summary = Invoke-ReadbackFixture -PrivateProof $receipt
            ($summary | ConvertFrom-Json).result | Should -Be 'passed'
            ($summary | ConvertFrom-Json).provenance.schema | Should -Be 2
            $summary | Should -Not -Match 'fixture-model|emulator-5560|logcat|observations'
            (Get-Content "$project/downloads.txt") -join ',' | Should -BeExactly 'Swypetris.apk,update.json,SHA256SUMS.txt,local-release-provenance.json'
        }
        It 'rejects a public record derived from a different regression receipt' {
            $other = $receipt.Clone()
            $other.regressionSha256 = '7' * 64
            { Invoke-ReadbackFixture -PrivateProof $other } | Should -Throw
        }
        It 'rejects a release containing any unexpected public attachment' {
            { Invoke-ReadbackFixture -Extra } | Should -Throw '*asset inventory*'
        }
        It 'rejects mismatched proof and APK version codes' {
            $receipt.versionCode = 43
            { Invoke-ReadbackFixture } | Should -Throw '*version code differs*'
        }
        It 'rejects changed APK bytes even if the API digest matches' {
            Set-Content "$source/Swypetris.apk" 'swapped'
            { Invoke-ReadbackFixture } | Should -Throw '*artifact mismatch*'
        }
        It 'rejects a substituted v2 signing certificate' {
            $receipt.certificates.app = '1' * 64
            { Invoke-ReadbackFixture } | Should -Throw '*certificate differs*'
        }
    }
}
