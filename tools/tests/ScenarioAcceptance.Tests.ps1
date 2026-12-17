BeforeAll {
    $module = Import-Module "$PSScriptRoot/../release/ReleaseAcceptance.psm1" -PassThru
    function Test-ReceiptIdentity($Actual,$Expected) {
        & $module { param($value,$id) Test-ReceiptIdentity $value $id } $Actual $Expected
    }
    function Read-AcceptanceFile($Directory,$Reference) {
        $path = Join-Path $Directory $Reference.file
        if ((Get-FileHash -LiteralPath $path -ErrorAction Stop).Hash -ne $Reference.sha256) { throw 'Reference mismatch.' }
        $path
    }
    function Write-ScenarioFixture($Name,$Text) {
        $path = Join-Path $TestDrive $Name
        if ($Text -is [byte[]]) { [IO.File]::WriteAllBytes($path,$Text) }
        else { [IO.File]::WriteAllText($path,$Text) }
        @{file=$Name; sha256=(Get-FileHash $path).Hash.ToLowerInvariant()}
    }
    $identity = @{
        package='ru.itoltec.swypetris'; version='1.11.6'; versionCode=39; commit=('a' * 40)
        apkSha256=('b' * 64); certificateSha256=('c' * 64)
    }
    function New-ScenarioFixture($Case,$Argument,$Files) {
        $class,$method = $Case.Split('.')
        $log = @(
            "am instrument -w -r -e class ru.itoltec.swypetris.$class#$method -e $($Argument.Replace('=',' ')) ru.itoltec.swypetris.test/androidx.test.runner.AndroidJUnitRunner"
            "INSTRUMENTATION_STATUS: class=ru.itoltec.swypetris.$class"
            "INSTRUMENTATION_STATUS: test=$method"
            'INSTRUMENTATION_STATUS: numtests=1'
            'INSTRUMENTATION_STATUS_CODE: 1'
            'INSTRUMENTATION_STATUS_CODE: 0'
            'OK (1 test)'
            'INSTRUMENTATION_CODE: -1'
        ) -join [char]10
        @{identity=$identity.Clone(); case=$Case; argument=$Argument; result='passed'
          log=(Write-ScenarioFixture "$class.log" $log); files=$Files}
    }
    $palettes = 'classic','monokai','gruvbox','vscode','dracula','nord','solarized_light','solarized_dark',
        'github_light','tokyo_night','catppuccin','synthwave_84'
    $png = [Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=')
    $tab = [char]9
    $manifest = @("frame$($tab)width$($tab)height$($tab)argb_sha256")
    $frames = foreach ($prefix in 'round-small','round-large','postcard') {
        foreach ($time in 0,300,755,756,757,1405,1406,1407,2055,2056,2057,2400,4000,4199,4200) {
            $name = "$prefix-$time.png"
            $manifest += @($name,1,1,('d' * 64)) -join $tab
            Write-ScenarioFixture $name $png
        }
    }
    $frames += Write-ScenarioFixture 'manifest.tsv' ($manifest -join [char]10)
    $materials = foreach ($palette in $palettes) {
        Write-ScenarioFixture "$palette-gfx-frames.txt" 'Graphics info'
        Write-ScenarioFixture "$palette-real-activity.png" $png
    }
    $samples = @('round,theme,settleSeconds,sampleSeconds,gfxResetToDumpRequestSeconds,gfxFile,memoryFile')
    $menu = foreach ($round in 1,2) {
        foreach ($palette in $palettes) {
            $prefix = "round$round-$palette"
            $samples += "$round,$palette,0.5,3.0,3.1,$prefix-gfx-frames.txt,$prefix-memory.txt"
            Write-ScenarioFixture "$prefix-gfx-frames.txt" 'Graphics info'
            Write-ScenarioFixture "$prefix-memory.txt" 'Memory info'
        }
    }
    $menu += Write-ScenarioFixture 'samples.csv' ($samples -join [char]10)
    $menu += Write-ScenarioFixture 'lifecycle.txt' 'Background/resume and immediate game/menu roundtrip preserved the same game object and theme=classic.'
    $fixture = @(
        Write-ScenarioFixture 'fixture-badging.txt' "package: name='ru.itoltec.swypetris' versionCode='38' versionName='1.11.5'"
        Write-ScenarioFixture 'fixture-signer.txt' "Signer #1 certificate SHA-256 digest: $($identity.certificateSha256)"
    )
    $pre = @(
        New-ScenarioFixture 'FireworkRenderingTest.exportsDeterministicBoundaryFrames' 'fireworkPhase=release-v1_11_6' $frames
        New-ScenarioFixture 'MaterialFrameEvidenceTest.realActivityFrames' 'materialFrames=true' $materials
        New-ScenarioFixture 'MenuFrameEvidenceTest.realMenuFrames' 'menuFrames=true' $menu
    )
    $post = New-ScenarioFixture 'SignedUpdateScenarioTest.liveGitHubDownloadChecksSignerBeforeInstaller' 'signedUpdateVersion=1.11.6' $fixture
    . (Join-Path $PSScriptRoot '../release/ScenarioAcceptance.ps1')
}
Describe 'Independent supplemental release scenarios' {
    It 'keeps live signed update independent from the three activated prepublication cases' {
        $before = Get-ScenarioAcceptance $identity $pre $TestDrive
        $before.PrePassed | Should -BeTrue
        $before.PostPassed | Should -BeFalse
        $before.Missing.Count | Should -Be 0
        $after = Get-ScenarioAcceptance $identity @($post) $TestDrive
        $after.PostPassed | Should -BeTrue
        $after.PrePassed | Should -BeFalse
    }
    It 'rejects missing and duplicate records' {
        (Get-ScenarioAcceptance $identity @() $TestDrive).Missing.Count | Should -Be 3
        (Get-ScenarioAcceptance $identity @($post,$post) $TestDrive).PostPassed | Should -BeFalse
    }
    It 'checks all exact identity fields' {
        foreach ($field in $identity.Keys) {
            $record = $post.Clone()
            $record.identity = $identity.Clone()
            $record.identity[$field] = 'wrong'
            (Get-ScenarioAcceptance $identity @($record) $TestDrive).PostPassed | Should -BeFalse
        }
    }
    It 'rejects a missing frame, unpaired screenshot, or absent lifecycle result' {
        foreach ($source in $pre) {
            $record = $source.Clone()
            $record.files = @($source.files | Where-Object { $_.file -notin 'postcard-4200.png','classic-real-activity.png','lifecycle.txt' })
            (Get-ScenarioAcceptance $identity @($record) $TestDrive).Missing | Should -Contain $record.case
        }
    }
    It 'rejects wrong release phase or missing activation' {
        foreach ($source in $pre) {
            $record = $source.Clone()
            $record.argument = 'unrelated=true'
            (Get-ScenarioAcceptance $identity @($record) $TestDrive).Missing | Should -Contain $record.case
        }
    }
    It 'rejects the same version, wrong signer, or corrupt fixture file' {
        $null = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'wrong')
        $record = $post.Clone()
        $record.files = @($fixture[0],$fixture[1].Clone())
        $record.files[1].sha256 = 'f' * 64
        (Get-ScenarioAcceptance $identity @($record) $TestDrive).PostPassed | Should -BeFalse
        $record.files[1] = Write-ScenarioFixture 'wrong/fixture-signer.txt' ("Signer #1 certificate SHA-256 digest: " + ('f' * 64))
        (Get-ScenarioAcceptance $identity @($record) $TestDrive).PostPassed | Should -BeFalse
        $record.files[1] = $fixture[1]
        $record.files[0] = Write-ScenarioFixture 'wrong/fixture-badging.txt' "package: name='ru.itoltec.swypetris' versionCode='39' versionName='1.11.6'"
        (Get-ScenarioAcceptance $identity @($record) $TestDrive).PostPassed | Should -BeFalse
    }
    It 'rejects negative signer and unactivated tests, wrong method and aborted instrumentation' {
        $record = $post.Clone()
        $log = [IO.File]::ReadAllText((Join-Path $TestDrive $post.log.file))
        foreach ($bad in @(
            $log.Replace('-e class','-e expectSignerMismatch true -e class'),
            $log.Replace('-e signedUpdateVersion 1.11.6',''),
            $log.Replace('test=live','test=wrong'),
            $log.Replace('INSTRUMENTATION_CODE: -1','INSTRUMENTATION_CODE: 0')
        )) {
            $record.log = Write-ScenarioFixture 'negative.log' $bad
            (Get-ScenarioAcceptance $identity @($record) $TestDrive).PostPassed | Should -BeFalse
        }
    }
    It 'rejects a stale success line before instrumentation has finished' {
        $record = $post.Clone()
        $lines = [IO.File]::ReadAllLines((Join-Path $TestDrive $post.log.file))
        $lines[5],$lines[6] = $lines[6],$lines[5]
        $record.log = Write-ScenarioFixture 'wrong-order.log' ($lines -join [char]10)
        (Get-ScenarioAcceptance $identity @($record) $TestDrive).PostPassed | Should -BeFalse
    }
    It 'requires all three prepublication scenarios before publication' {
        $partial = Get-ScenarioAcceptance $identity @($pre[0],$pre[2]) $TestDrive
        $partial.PrePassed | Should -BeFalse
        $partial.Missing | Should -Contain $pre[1].case
    }
    It 'never turns a skipped result into a pass even when the file hash is correct' {
        $record = $post.Clone()
        $log = [IO.File]::ReadAllText((Join-Path $TestDrive $post.log.file))
        $record.log = Write-ScenarioFixture 'skipped.log' ($log.Replace('STATUS_CODE: 0','STATUS_CODE: -4'))
        (Get-ScenarioAcceptance $identity @($record) $TestDrive).PostPassed | Should -BeFalse
    }
}
