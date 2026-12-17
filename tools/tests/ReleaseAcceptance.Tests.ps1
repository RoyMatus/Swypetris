BeforeAll {
    $module = Import-Module "$PSScriptRoot/../release/ReleaseAcceptance.psm1" -Force -PassThru
    function New-Reference($Name,$Data) {
        $path = Join-Path $TestDrive $Name
        $Data | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path
        @{file=$Name;sha256=(Get-FileHash $path).Hash.ToLowerInvariant()}
    }
    function Get-TestDecision {
        & $module {
            param($root,$id,$bundle,$cases)
            Get-ReleaseDecision $root $id $bundle $cases ('d'*64)
        } $TestDrive $id $bundle $cases
    }
}
Describe 'Release acceptance' {
    BeforeEach {
        $id=@{commit='a'*40;version='1.2.3';versionCode=39;package='ru.itoltec.swypetris';apkSha256='b'*64;certificateSha256='c'*64}
        $manifest=@('E: manifest (line=2)','A: package="ru.itoltec.swypetris"','A: android:versionCode(0x0101021b)=39',
            'A: android:versionName(0x0101021c)="1.2.3"','E: application (line=11)')
        $physical=@{identity=$id;result='passed';physical=$true;fromVersionCode=38;previousSigner=$id.certificateSha256
            update=$true;dataPreserved=$true;launch=$true;evidence=(New-Reference physical-log.json 'operator observations')}
        $review=@{identity=$id;channel='GitHub';authorized=$true;compliance='passed';notesSha256='e'*64
            authorization=(New-Reference permission.json 'explicit permission');report=(New-Reference report.json 'review')}
        $bundle=@{schema=1;identity=$id;physical=(New-Reference physical.json $physical);reviews=@{GitHub=(New-Reference review.json $review)}
            channels=@{GitHub=@();RuStore=@()};scenarios=@()}
        $cases=@{PrePassed=$true;PostPassed=$false;Missing=@()}
    }
    It 'accepts a signed manifest with the expected package and version' {
        & $module { param($xml,$identity) Assert-ReleaseManifest $xml $identity } $manifest $id
    }
    It 'refuses a manifest containing <_>' -ForEach @('android.permission.REQUEST_INSTALL_PACKAGES',
        'android.permission.INSTALL_PACKAGES','android.permission.UPDATE_PACKAGES_WITHOUT_USER_ACTION',
        'android:debuggable(0x0101000f)=true','android:debuggable(0x0101000f)=@unknown') {
        $manifest += "A: $_"
        { & $module { param($xml,$identity) Assert-ReleaseManifest $xml $identity } $manifest $id } | Should -Throw '*manifest*'
    }
    It 'requires actual matching manifest data' {
        foreach ($bad in @('other.app','1.2.4','40')) {
            $xml=$manifest -replace 'ru.itoltec.swypetris|1\.2\.3|39',$bad
            { & $module { param($data,$identity) Assert-ReleaseManifest $data $identity } $xml $id } | Should -Throw '*manifest*'
        }
    }
    It 'allows the first GitHub release before live download and independently holds RuStore' {
        $r=Get-TestDecision
        $r.GitHub.CanPublish | Should -BeTrue
        $r.RuStore.CanPublish | Should -BeFalse
        $r.PostPassed | Should -BeFalse
        $r.PublicFiles | Should -BeFalse
        $r.Complete | Should -BeFalse
    }
    It 'blocks a different APK even with the same version' {
        $id.apkSha256='f'*64
        (Get-TestDecision).GitHub.CanPublish | Should -BeFalse
    }
    It 'holds every missing or skipped prepublication case' {
        $cases.PrePassed=$false
        $cases.PostPassed=$true
        (Get-TestDecision).GitHub.CanPublish | Should -BeFalse
    }
    It 'requires explicit authorization, compliance and original evidence' -ForEach @('authorized','report','authorization','compliance') {
        $review.Remove($_)
        $bundle.reviews.GitHub=New-Reference incomplete.json $review
        (Get-TestDecision).GitHub.CanPublish | Should -BeFalse
    }
    It 'requires verified old-to-new physical acceptance including <_>' -ForEach @('result','physical','fromVersionCode','previousSigner','update','dataPreserved','launch','evidence') {
        $physical.Remove($_)
        $bundle.physical=New-Reference incomplete.json $physical
        (Get-TestDecision).GitHub.CanPublish | Should -BeFalse
    }
    It 'refuses modified, empty, unbound and external observations' {
        $ref=New-Reference local.json 'content'
        Set-Content "$TestDrive/local.json" 'edited'
        foreach ($file in 'local.json','../local.json','C:/private','a:b','') {
            $ref.file=$file
            { & $module {param($root,$r) Read-AcceptanceFile $root $r} $TestDrive $ref } | Should -Throw
        }
    }
    It 'does not promote missing channel history to a clean slate' {
        $bundle.channels.Remove('GitHub')
        (Get-TestDecision).GitHub.CanPublish | Should -BeFalse
    }
    It 'keeps public-file verification independent of the postpublication scenario' {
        $audit=New-Reference api.json 'public readback'
        $bundle.channels.GitHub=@(New-Reference public.json @{identity=$id;channel='GitHub';state='Public';remoteId='42';
            evidenceFile=$audit.file;evidenceSha256=$audit.sha256;apkSha256=$id.apkSha256
            publicUrl='https://github.com/RoyMatus/Swypetris/releases/tag/v1.2.3'})
        $summary=@{result='passed';commit=$id.commit;tag='v1.2.3';files=@{version=$id.version;versionCode=39;sha256=$id.apkSha256}
            certificateSha256=$id.certificateSha256;provenance=@{schema=2;sha256='d'*64}}
        $bundle.published=New-Reference verified.json $summary
        $r=Get-TestDecision
        $r.GitHub.CanPublish | Should -BeFalse
        $r.PublicFiles | Should -BeTrue
        $r.PostPassed | Should -BeFalse
        $cases.PostPassed=$true
        (Get-TestDecision).PostPassed | Should -BeTrue
        $summary.result=$true
        $bundle.published=New-Reference coerced.json $summary
        (Get-TestDecision).PublicFiles | Should -BeFalse
        $summary.result='passed'
        $summary.provenance.sha256='e'*64
        $bundle.published=New-Reference changed.json $summary
        (Get-TestDecision).PublicFiles | Should -BeFalse
    }
}
