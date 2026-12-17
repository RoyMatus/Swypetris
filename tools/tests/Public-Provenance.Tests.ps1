BeforeAll {
    . (Join-Path $PSScriptRoot '../release/Local-Release.ps1')
    function New-PrivateFixture {
        @{
            schema=1; kind='swypetris-local-release'; repository='RoyMatus/Swypetris'; result='passed'
            commit=('a' * 40); version='1.2.3'; regressionSha256=('b' * 64)
            package='ru.itoltec.swypetris'; versionCode=39; gate='Full'; buildSha256=('3' * 64)
            certificates=@{app=('c' * 64);upload=('d' * 64); operator='private-value'}
            artifacts=@(foreach ($name in @('Swypetris.apk','Swypetris-1.2.3.aab','update.json','SHA256SUMS.txt')) {
                @{name=$name;size=1;sha256=('e' * 64);path='C:\private-value'}
            })
            smoke=@{result='passed';serial='emulator-5560';model='private-value';files=@(
                @{name='observations.json';size=1;sha256=('f' * 64)},
                @{name='logcat.txt';size=1;sha256=('f' * 64)}
            )}
        }
    }
}
Describe 'Release proof privacy and identity' {
    BeforeEach {
        $proof = New-PrivateFixture
        $path = Join-Path $TestDrive 'local-release-provenance.json'
    }
    It 'exports only a minimal public record with no runtime or operator details' {
        $bytes = ConvertTo-PublicReleaseBytes -Proof $proof
        ($bytes -is [byte[]]) | Should -BeTrue
        [Text.Encoding]::UTF8.GetString($bytes) | Should -Not -Match 'private-value|emulator|serial|model|path|logcat|observations'
        [IO.File]::WriteAllBytes($path, $bytes)
        $public = Read-PublicReleaseProvenance $path $proof.commit $proof.version -PrivateProof $proof
        $public.schema | Should -Be 2
        $public.smokeSha256 | Should -Match '^[a-f0-9]{64}\z'
        $public.certificates.app | Should -BeExactly $proof.certificates.app
        $public.artifacts.Count | Should -Be 4
        $public.artifacts[0].sha256 | Should -BeExactly $proof.artifacts[0].sha256
        $public.versionCode | Should -Be 39
        $public.gate | Should -BeExactly Full
    }
    It 're-derives the exact public bytes from a reloaded private receipt' {
        $proof.smoke.files += @{name='game.png';size=350123L;sha256=('2' * 64)}
        $proof.verifiedUtc = [datetimeoffset]::UtcNow.ToString('o')
        [IO.File]::WriteAllBytes($path, (ConvertTo-PublicReleaseBytes $proof))
        $privatePath = Join-Path $TestDrive 'private.json'
        $proof | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $privatePath -Encoding utf8NoBOM
        $reload = Get-Content -LiteralPath $privatePath -Raw | ConvertFrom-Json
        (Read-PublicReleaseProvenance $path $proof.commit $proof.version $reload).schema | Should -Be 2
    }
    It 'reads the original v1 record but refuses to publish it again' {
        $proof | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
        (Read-PublicReleaseProvenance $path $proof.commit $proof.version).schema | Should -Be 1
        { Read-PublicReleaseProvenance $path $proof.commit $proof.version -PrivateProof $proof } | Should -Throw
        $proof.smoke.serial = 'physical'
        $proof | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $path
        { Read-PublicReleaseProvenance $path $proof.commit $proof.version } | Should -Throw
    }
    It 'validates the private record before any projection' {
        $proof.smoke.result = 'failed'
        { New-PublicReleaseProvenance $proof } | Should -Throw
        $proof.smoke.result = 'passed'
        $proof.smoke.serial = 'physical'
        { New-PublicReleaseProvenance $proof } | Should -Throw
        $proof.smoke.serial = 'emulator-5560'
        $proof.smoke.files = @($proof.smoke.files[0])
        { New-PublicReleaseProvenance $proof } | Should -Throw
    }
    It 'rejects invalid <Field> in the private record' -ForEach @(
        @{ Field='gate'; Value='PR' },
        @{ Field='package'; Value='foreign.app' },
        @{ Field='buildSha256'; Value="bad" },
        @{ Field='regressionSha256'; Value=(('a' * 64)+[char]10) },
        @{ Field='versionCode'; Value=0 },
        @{ Field='versionCode'; Value='39' },
        @{ Field='versionCode'; Value=$true },
        @{ Field='commit'; Value=@('a' * 40) }
    ) {
        $proof[$Field] = $Value
        { ConvertTo-PublicReleaseBytes $proof } | Should -Throw
    }
    It 'rejects malformed or nonscalar nested fields' {
        $proof.artifacts[0].size = '1'
        { New-PublicReleaseProvenance $proof } | Should -Throw
        $proof.artifacts[0].size = 1
        $proof.certificates.app = @('c' * 64)
        { New-PublicReleaseProvenance $proof } | Should -Throw
        $proof.certificates.app = 'c' * 64
        $proof.smoke.files[0].sha256 = 'a'
        { New-PublicReleaseProvenance $proof } | Should -Throw
    }
    It 'pins the exact commit and version even without the private record' {
        [IO.File]::WriteAllBytes($path, (ConvertTo-PublicReleaseBytes $proof))
        (Read-PublicReleaseProvenance $path $proof.commit $proof.version).schema | Should -Be 2
        { Read-PublicReleaseProvenance $path ('b' * 40) $proof.version } | Should -Throw
        { Read-PublicReleaseProvenance $path $proof.commit '1.2.4' } | Should -Throw
    }
    It 'rejects extra keys at any depth, duplicate properties and invalid public values' {
        $text = [Text.Encoding]::UTF8.GetString((ConvertTo-PublicReleaseBytes $proof))
        foreach ($replacement in @(
            @('"schema":2','"schema":1,"schema":2'),
            @('"schema":2','"path":"bad","schema":2'),
            @('"app":','"operator":"bad","app":'),
            @('"size":1','"diagnostic":"bad","size":1'),
            @('"size":1','"size":"1"'),
            @('"gate":"Full"','"gate":"PR"'),
            @('"versionCode":39','"versionCode":true'),
            @('Swypetris.apk','../Swypetris.apk'),
            @('ru.itoltec.swypetris','foreign.app'),
            @(('e' * 64),'bad')
        )) {
            $bad = $text.Replace($replacement[0], $replacement[1])
            $bad | Should -Not -BeExactly $text
            [IO.File]::WriteAllText($path,$bad)
            { Read-PublicReleaseProvenance $path $proof.commit $proof.version } | Should -Throw
        }
    }
    It 'rejects oversized and malformed UTF-8 before parsing' {
        foreach ($bad in @([byte[]]@(255,254,0),[byte[]]::new(65537))) {
            [IO.File]::WriteAllBytes($path,$bad)
            { Read-PublicReleaseProvenance $path $proof.commit $proof.version } | Should -Throw
        }
    }
    It 'pins canonical bytes and detects substituted valid digests against the private record' {
        $text = [Text.Encoding]::UTF8.GetString((ConvertTo-PublicReleaseBytes $proof))
        foreach ($hash in @('b','c','d','e','3')) {
            [IO.File]::WriteAllText($path,$text.Replace(($hash * 64),('0' * 64)))
            { Read-PublicReleaseProvenance $path $proof.commit $proof.version $proof } | Should -Throw
        }
        [IO.File]::WriteAllText($path,$text + ' ')
        { Read-PublicReleaseProvenance $path $proof.commit $proof.version $proof } | Should -Throw
        [IO.File]::WriteAllText($path,$text)
        $proof.smoke.files[0].sha256 = 'a' * 64
        { Read-PublicReleaseProvenance $path $proof.commit $proof.version $proof } | Should -Throw
    }
}
