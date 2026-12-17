BeforeAll {
    . (Join-Path $PSScriptRoot '../release/Local-Release.ps1')
    function New-Proof {
        return @{
            schema=1; kind='swypetris-local-release'; repository='RoyMatus/Swypetris'; result='passed'
            commit=('a' * 40); version='1.2.3'; regressionSha256=('b' * 64)
            certificates=@{app=('c' * 64);upload=('d' * 64)}
            artifacts=@(foreach ($name in @('Swypetris.apk','Swypetris-1.2.3.aab','update.json','SHA256SUMS.txt')) {
                @{name=$name;size=1;sha256=('e' * 64)}
            })
            smoke=@{result='passed';serial='emulator-5560';files=@(
                @{name='observations.json';size=1;sha256=('f' * 64)},
                @{name='logcat.txt';size=1;sha256=('f' * 64)}
            )}
        }
    }
    function Invoke-GitHubRest { param($Client,$Method,$Path) }
    function git { param([Parameter(ValueFromRemainingArguments)]$Arguments) }
    function Invoke-ReleaseAdbFixture { param([Parameter(ValueFromRemainingArguments)]$Arguments) }
}
Describe 'Local release provenance' {
    It 'accepts the complete exact-commit artifact and signed runtime record' {
        { Assert-LocalReleaseProvenance (New-Proof) ('a' * 40) '1.2.3' } | Should -Not -Throw
    }
    It 'rejects a different commit or version' {
        { Assert-LocalReleaseProvenance (New-Proof) ('b' * 40) '1.2.3' } | Should -Throw
        { Assert-LocalReleaseProvenance (New-Proof) ('a' * 40) '1.2.4' } | Should -Throw
    }
    It 'rejects incomplete failed or foreign provenance' {
        foreach ($field in @('schema','kind','repository','result','regressionSha256')) {
            $proof = New-Proof
            $proof[$field] = 'invalid'
            { Assert-LocalReleaseProvenance $proof ('a' * 40) '1.2.3' } | Should -Throw
        }
    }
    It 'rejects absent duplicate or path-traversing artifacts' {
        foreach ($name in @('Swypetris.apk','../Swypetris.apk')) {
            $proof = New-Proof
            $proof.artifacts[1].name = $name
            { Assert-LocalReleaseProvenance $proof ('a' * 40) '1.2.3' } | Should -Throw
        }
        $proof = New-Proof
        $proof.artifacts = @($proof.artifacts[0])
        { Assert-LocalReleaseProvenance $proof ('a' * 40) '1.2.3' } | Should -Throw
    }
    It 'rejects malformed hashes empty artifacts and missing signing evidence' {
        $proof = New-Proof
        $proof.artifacts[0].sha256 = 'wrong'
        { Assert-LocalReleaseProvenance $proof ('a' * 40) '1.2.3' } | Should -Throw
        $proof = New-Proof
        $proof.artifacts[0].size = 0
        { Assert-LocalReleaseProvenance $proof ('a' * 40) '1.2.3' } | Should -Throw
        $proof = New-Proof
        $proof.certificates.upload = ''
        { Assert-LocalReleaseProvenance $proof ('a' * 40) '1.2.3' } | Should -Throw
    }
    It 'rejects missing runtime diagnostics failed smoke or a physical device' {
        $proof = New-Proof
        $proof.smoke.files[0].name = 'other.json'
        { Assert-LocalReleaseProvenance $proof ('a' * 40) '1.2.3' } | Should -Throw
        $proof = New-Proof
        $proof.smoke.result = 'failed'
        { Assert-LocalReleaseProvenance $proof ('a' * 40) '1.2.3' } | Should -Throw
        $proof = New-Proof
        $proof.smoke.serial = 'pixel-7'
        { Assert-LocalReleaseProvenance $proof ('a' * 40) '1.2.3' } | Should -Throw
    }
    It 'detects tampered missing or truncated snapshot files' {
        $path = Join-Path $TestDrive 'Swypetris.apk'
        Set-Content -LiteralPath $path -Value 'original'
        $entry = Get-LocalReleaseArtifact $path
        { Assert-LocalReleaseArtifact $entry $path } | Should -Not -Throw
        Set-Content -LiteralPath $path -Value 'modified'
        { Assert-LocalReleaseArtifact $entry $path } | Should -Throw
        Clear-Content -LiteralPath $path
        { Assert-LocalReleaseArtifact $entry $path } | Should -Throw
        Remove-Item -LiteralPath $path
        { Assert-LocalReleaseArtifact $entry $path } | Should -Throw
    }
}
Describe 'Exact main release prerequisite' {
    BeforeEach {
        Mock git { $global:LASTEXITCODE = 0; if ($Arguments -contains 'rev-parse') { 'a' * 40 } }
        Mock Invoke-GitHubRest { @{object=@{type='commit';sha=('a' * 40)}} }
    }
    It 'accepts clean exact remote main' {
        { Assert-LocalReleaseMain @{} $TestDrive ('a' * 40) } | Should -Not -Throw
    }
    It 'rejects changed remote main' {
        Mock Invoke-GitHubRest { @{object=@{type='commit';sha=('b' * 40)}} }
        { Assert-LocalReleaseMain @{} $TestDrive ('a' * 40) } | Should -Throw '*current remote main*'
    }
    It 'rejects dirty checkout' {
        Mock git { $global:LASTEXITCODE = 0; if ($Arguments -contains 'rev-parse') { 'a' * 40 } else { ' M changed.kt' } }
        { Assert-LocalReleaseMain @{} $TestDrive ('a' * 40) } | Should -Throw '*clean*'
    }
}

Describe 'Release regression snapshot relocation' {
    It 'copies bound Windows report paths without requiring Linux evidence' {
        $source = Join-Path $TestDrive 'source'
        $target = Join-Path $TestDrive 'release/regression'
        New-Item -ItemType Directory -Path "$source/android" -Force | Out-Null
        Set-Content "$source/android/result.xml" '<testsuite/>'
        Set-Content "$source/pester.log" 'passed'
        @{files=@{'android/result.xml'=(Get-FileHash "$source/android/result.xml").Hash.ToLowerInvariant();'pester.log'=(Get-FileHash "$source/pester.log").Hash.ToLowerInvariant()};checks=@(@{name='pester'})} |
            ConvertTo-Json -Depth 6 | Set-Content "$source/evidence.json"
        Copy-LocalReleaseRegression "$source/evidence.json" $target
        (Get-FileHash "$target/evidence.json").Hash | Should -Be (Get-FileHash "$source/evidence.json").Hash
        (Get-FileHash "$target/android/result.xml").Hash | Should -Be (Get-FileHash "$source/android/result.xml").Hash
        (Get-FileHash "$target/pester.log").Hash | Should -Be (Get-FileHash "$source/pester.log").Hash
        Test-Path "$target/linux" | Should -BeFalse
    }
    It 'rejects changed report bytes during copying' {
        $source = Join-Path $TestDrive 'bad'
        New-Item -ItemType Directory -Path $source -Force | Out-Null
        Set-Content "$source/report.log" 'changed'
        @{files=@{'report.log'=('a' * 64)};checks=@()} | ConvertTo-Json | Set-Content "$source/evidence.json"
        { Copy-LocalReleaseRegression "$source/evidence.json" (Join-Path $TestDrive 'bad-copy') } | Should -Throw '*hash mismatch*'
    }
}

Describe 'Explicit local publication' {
    BeforeEach {
        $proof = New-Proof
        $directory = Join-Path $TestDrive 'release'
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
        $proof.package = 'ru.itoltec.swypetris'
        $proof.versionCode = 12
        $proof.gate = 'Full'
        $proof.smoke.model = 'local-only'
        $null = New-Item -ItemType Directory -Path "$directory/smoke","$directory/regression" -Force
        foreach ($name in 'Swypetris.apk','Swypetris-1.2.3.aab','SHA256SUMS.txt','smoke/logcat.txt') { Set-Content (Join-Path $directory $name) 'fixture' }
        @{versionCode=12;versionName=$proof.version;sha256=(Get-LocalReleaseArtifact "$directory/Swypetris.apk").sha256} |
            ConvertTo-Json | Set-Content "$directory/update.json"
        @{mode='Full';result='passed';head=$proof.commit} | ConvertTo-Json | Set-Content "$directory/regression/evidence.json"
        @{commit=$proof.commit;result='passed';version=$proof.version;roles=@(
            foreach ($role in 'app','upload') { @{role=$role;certificateSha256=$proof.certificates.$role} }
        )} | ConvertTo-Json -Depth 4 | Set-Content "$directory/signed-build.json"
        Set-Content "$directory/smoke/observations.json" '["signed release launch, settings, game, pause/continue passed"]'
        $proof.artifacts = @($proof.artifacts | ForEach-Object { Get-LocalReleaseArtifact (Join-Path $directory $_.name) })
        $proof.smoke.files = @($proof.smoke.files | ForEach-Object { Get-LocalReleaseArtifact (Join-Path $directory 'smoke' $_.name) })
        $proof.regressionSha256 = (Get-LocalReleaseArtifact "$directory/regression/evidence.json").sha256
        $proof.buildSha256 = (Get-LocalReleaseArtifact "$directory/signed-build.json").sha256
        $acceptance = @{
            Identity=@{commit=$proof.commit;version=$proof.version;versionCode=$proof.versionCode;package=$proof.package
                certificateSha256=$proof.certificates.app;apkSha256=$proof.artifacts[0].sha256}
            GitHub=@{CanPublish=$true}
            GitHubNotesSha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes('notes'))).ToLowerInvariant()
        }
        Mock Assert-LocalReleaseMain {}
        Mock Invoke-GitHubRest {
            param($Client,$Method,$Path,$Body)
            if ($Method -eq 'Get') {
                $response = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]::NotFound)
                throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Not found', $response)
            }
            if ($Path -eq 'releases') { return @{id=23;draft=$true;tag_name='v1.2.3'} }
            if ($Method -eq 'Patch') { return @{id=23;draft=$false;tag_name='v1.2.3'} }
        }
        Mock Invoke-RestMethod {
            param($Uri,$InFile,$Body)
            if ($Body) {
                if ($InFile -or $Body -isnot [byte[]] -or $Uri -notlike '*name=local-release-provenance.json') { throw 'Unexpected upload' }
                $json = [Text.Encoding]::UTF8.GetString($Body)
                if (($json | ConvertFrom-Json).schema -ne 2 -or $json -match 'serial|model|local-only|logcat|emulator') { throw 'Private metadata' }
                return @{name='local-release-provenance.json';size=$Body.Length;digest=('sha256:' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Body)).ToLowerInvariant())}
            }
            @{name=[IO.Path]::GetFileName($InFile);size=(Get-Item $InFile).Length;digest=('sha256:' + (Get-FileHash $InFile).Hash.ToLowerInvariant())}
        }
    }
    It 'blocks an exact signed snapshot without separate release authorization and acceptance' {
        { Invoke-LocalReleasePublication @{} $TestDrive $proof $directory 'notes' } | Should -Throw '*acceptance*'
        Should -Invoke Invoke-GitHubRest -Times 0
    }
    It 'blocks changes to reviewed release notes' {
        { Invoke-LocalReleasePublication @{} $TestDrive $proof $directory 'other' -Acceptance $acceptance } | Should -Throw '*acceptance*'
        Should -Invoke Invoke-GitHubRest -Times 0
    }
    It 'WhatIf performs no tag release or asset writes' {
        Invoke-LocalReleasePublication @{} $TestDrive $proof $directory 'notes' -Acceptance $acceptance -WhatIf
        Should -Invoke Invoke-GitHubRest -Times 0 -ParameterFilter { $Method -ne 'Get' }
        Should -Invoke Invoke-RestMethod -Times 0
    }
    It 'refuses existing tags without any writes' {
        Mock Invoke-GitHubRest { @{object=@{sha=('a' * 40)}} } -ParameterFilter { $Method -eq 'Get' }
        { Invoke-LocalReleasePublication @{} $TestDrive $proof $directory 'notes' -Acceptance $acceptance } | Should -Throw '*Refusing to overwrite*'
        Should -Invoke Invoke-GitHubRest -Times 0 -ParameterFilter { $Method -ne 'Get' }
    }
    It 'does not treat service errors as absent releases' {
        Mock Invoke-GitHubRest {
            $response = [Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]::ServiceUnavailable)
            throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Unavailable', $response)
        } -ParameterFilter { $Method -eq 'Get' }
        { Invoke-LocalReleasePublication @{} $TestDrive $proof $directory 'notes' -Acceptance $acceptance } | Should -Throw '*Unavailable*'
        Should -Invoke Invoke-GitHubRest -Times 0 -ParameterFilter { $Method -ne 'Get' }
    }
    It 'never sends the original runtime proof to the upload endpoint' {
        $proof | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $directory 'local-release-provenance.json')
        $null = Invoke-LocalReleasePublication @{} $TestDrive $proof $directory 'notes' -Acceptance $acceptance
        Should -Invoke Invoke-RestMethod -Times 0 -Exactly -ParameterFilter {
            $InFile -and [IO.Path]::GetFileName($InFile) -ceq 'local-release-provenance.json'
        }
    }
    It 'uploads all four assets before making the draft public' {
        $published = Invoke-LocalReleasePublication @{} $TestDrive $proof $directory 'notes' -Acceptance $acceptance
        $published.draft | Should -BeFalse
        Should -Invoke Invoke-RestMethod -Times 4 -Exactly
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter { $Body -is [byte[]] }
        Should -Invoke Invoke-GitHubRest -Times 1 -Exactly -ParameterFilter { $Method -eq 'Patch' }
    }
    It 'blocks <_> substitution before creating a tag' -ForEach @(
        'signed-build.json','regression/evidence.json','smoke/logcat.txt','Swypetris.apk','update.json'
    ) {
        $file = $_
        Set-Content (Join-Path $directory $file) 'changed'
        { Invoke-LocalReleasePublication @{} $TestDrive $proof $directory 'notes' -Acceptance $acceptance } | Should -Throw '*mismatch*'
        Should -Invoke Invoke-GitHubRest -Times 0
    }
    It 'rejects a failed runtime with a refreshed file hash' {
        Set-Content "$directory/smoke/observations.json" '["failed"]'
        $proof.smoke.files[0] = Get-LocalReleaseArtifact "$directory/smoke/observations.json"
        { Invoke-LocalReleasePublication @{} $TestDrive $proof $directory 'notes' -Acceptance $acceptance } | Should -Throw '*signed runtime*'
    }
    It 'blocks an old private proof even for preview' {
        { Invoke-LocalReleasePublication @{} $TestDrive (New-Proof) $directory 'notes' -Acceptance $acceptance -WhatIf } | Should -Throw
        Should -Invoke Invoke-GitHubRest -Times 0
    }
    It 'leaves the draft unpublished if any upload digest mismatches' {
        Mock Invoke-RestMethod { @{name='Swypetris.apk';size=1;digest='sha256:bad'} }
        { Invoke-LocalReleasePublication @{} $TestDrive $proof $directory 'notes' -Acceptance $acceptance } | Should -Throw '*Uploaded draft asset mismatch*'
        Should -Invoke Invoke-GitHubRest -Times 0 -ParameterFilter { $Method -eq 'Patch' }
    }
}

Describe 'Signed release clean-device preparation' {
    It 'accepts an emulator with no installed app without uninstalling anything' {
        Mock Invoke-ReleaseAdbFixture { $global:LASTEXITCODE=0 }
        { Reset-LocalReleaseApp 'Invoke-ReleaseAdbFixture' 'emulator-5560' } | Should -Not -Throw
        Should -Invoke Invoke-ReleaseAdbFixture -Times 1 -Exactly -ParameterFilter { $Arguments -contains 'list' -and $Arguments -contains 'emulator-5560' }
        Should -Invoke Invoke-ReleaseAdbFixture -Times 0 -ParameterFilter { $Arguments -contains 'uninstall' }
    }
    It 'removes only the existing Swypetris app on the explicit emulator' {
        Mock Invoke-ReleaseAdbFixture {
            $global:LASTEXITCODE=0
            if ($Arguments -contains 'list') { 'package:ru.itoltec.swypetris' } else { 'Success' }
        }
        { Reset-LocalReleaseApp 'Invoke-ReleaseAdbFixture' 'emulator-5560' } | Should -Not -Throw
        Should -Invoke Invoke-ReleaseAdbFixture -Times 1 -Exactly -ParameterFilter { ($Arguments -join ' ') -ceq '-s emulator-5560 uninstall ru.itoltec.swypetris' }
    }
    It 'does not uninstall a similarly named package' {
        Mock Invoke-ReleaseAdbFixture { $global:LASTEXITCODE=0; 'package:ru.itoltec.swypetris.unrelated' }
        Reset-LocalReleaseApp 'Invoke-ReleaseAdbFixture' 'emulator-5560'
        Should -Invoke Invoke-ReleaseAdbFixture -Times 0 -ParameterFilter { $Arguments -contains 'uninstall' }
    }
    It 'fails before installation when package manager inspection fails' {
        Mock Invoke-ReleaseAdbFixture { $global:LASTEXITCODE=1 }
        { Reset-LocalReleaseApp 'Invoke-ReleaseAdbFixture' 'emulator-5560' } | Should -Throw '*Cannot inspect*'
        Should -Invoke Invoke-ReleaseAdbFixture -Times 0 -ParameterFilter { $Arguments -contains 'uninstall' }
    }
    It 'fails if uninstall reports failure even with native exit zero' {
        Mock Invoke-ReleaseAdbFixture {
            $global:LASTEXITCODE=0
            if ($Arguments -contains 'list') { 'package:ru.itoltec.swypetris' } else { 'Failure' }
        }
        { Reset-LocalReleaseApp 'Invoke-ReleaseAdbFixture' 'emulator-5560' } | Should -Throw '*Cannot reset*'
    }
}
