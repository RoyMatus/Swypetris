# Keep historical local evidence readable. Only the canonical v2 projection is publishable.
function Assert-ProvenanceDigest($Value) {
    if ($Value -isnot [string] -or $Value -cnotmatch '^[a-f0-9]{64}\z') { throw 'Invalid provenance digest.' }
}

function Get-ProvenanceFileRecord($Entry) {
    if ($Entry.name -isnot [string] -or $Entry.name -cnotmatch '^[A-Za-z0-9_.-]+\z' -or
        $Entry.name -in @('.','..') -or ($Entry.size -isnot [int] -and $Entry.size -isnot [long]) -or
        $Entry.size -le 0) { throw 'Invalid provenance file.' }
    Assert-ProvenanceDigest $Entry.sha256
    [ordered]@{name=$Entry.name; size=$Entry.size; sha256=$Entry.sha256}
}

function ConvertTo-ProvenanceJsonBytes($Record) {
    $json = ConvertTo-Json -InputObject $Record -Depth 6 -Compress -WarningAction Stop -ErrorAction Stop
    return ,([Text.Encoding]::UTF8.GetBytes($json))
}

function Get-PublicReleaseRecord($Proof, $SmokeSha256) {
    if ($Proof.commit -isnot [string] -or $Proof.commit -cnotmatch '^[a-f0-9]{40}\z' -or
        $Proof.version -isnot [string] -or $Proof.version -cnotmatch '^[0-9]+\.[0-9]+\.[0-9]+\z' -or
        ($Proof.versionCode -isnot [int] -and $Proof.versionCode -isnot [long]) -or
        $Proof.versionCode -le 0 -or $Proof.versionCode -gt [int]::MaxValue -or
        ![object]::Equals($Proof.repository,'RoyMatus/Swypetris') -or
        ![object]::Equals($Proof.package,'ru.itoltec.swypetris') -or
        ![object]::Equals($Proof.result,'passed') -or ![object]::Equals($Proof.gate,'Full') -or
        $Proof.artifacts -isnot [array] -or $Proof.artifacts.Count -ne 4) {
        throw 'Invalid public release identity or gates.'
    }
    Assert-ProvenanceDigest $Proof.regressionSha256
    Assert-ProvenanceDigest $Proof.buildSha256
    Assert-ProvenanceDigest $SmokeSha256
    Assert-ProvenanceDigest $Proof.certificates.app
    Assert-ProvenanceDigest $Proof.certificates.upload
    $artifacts = foreach ($name in @('Swypetris.apk', "Swypetris-$($Proof.version).aab", 'update.json', 'SHA256SUMS.txt')) {
        $matchesByName = @($Proof.artifacts | Where-Object { [object]::Equals($_.name,$name) })
        if ($matchesByName.Count -ne 1) { throw 'Invalid public artifact inventory.' }
        Get-ProvenanceFileRecord $matchesByName[0]
    }
    # Rebuild nested records from scalars. Never serialize private subtrees here.
    [ordered]@{
        schema=2; kind='swypetris-public-release'; repository='RoyMatus/Swypetris'
        commit=$Proof.commit; package='ru.itoltec.swypetris'; version=$Proof.version; versionCode=$Proof.versionCode
        result='passed'; gate='Full'; regressionSha256=$Proof.regressionSha256
        buildSha256=$Proof.buildSha256; smokeSha256=$SmokeSha256
        certificates=[ordered]@{app=$Proof.certificates.app; upload=$Proof.certificates.upload}
        artifacts=$artifacts
    }
}

function Read-PublicReleaseProvenance {
    param([string]$Path, [string]$Commit, [string]$Version, [object]$PrivateProof)
    $file = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($file.Length -le 0 -or $file.Length -gt 64KB) { throw 'Invalid public provenance size.' }
    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    try {
        $json = [Text.UTF8Encoding]::new($false,$true).GetString($bytes).TrimStart([char]0xfeff)
        $proof = ConvertFrom-Json -InputObject $json -NoEnumerate -Depth 12 -ErrorAction Stop
    } catch { throw 'Malformed public release provenance.' }
    $bound = $PSBoundParameters.ContainsKey('PrivateProof')
    if (!$bound -and $proof.schema -eq 1) {
        Assert-LocalReleaseProvenance $proof $Commit $Version
        return $proof
    }
    if ($proof.schema -ne 2 -or $proof.kind -cne 'swypetris-public-release' -or
        $proof.commit -cne $Commit -or $proof.version -cne $Version) { throw 'Public release identity mismatch.' }
    # Byte comparison also rejects duplicate properties, unknown nested fields and extra JSON.
    $expected = if ($bound) {
        ,(ConvertTo-PublicReleaseBytes -Proof $PrivateProof)
    } else {
        ,(ConvertTo-ProvenanceJsonBytes (Get-PublicReleaseRecord $proof $proof.smokeSha256))
    }
    if (![Linq.Enumerable]::SequenceEqual[byte]($bytes,$expected)) { throw 'Public release provenance mismatch.' }
    return $proof
}

function New-PublicReleaseProvenance {
    param([object]$Proof)
    Assert-LocalReleaseProvenance $Proof $Proof.commit $Proof.version
    if (($Proof.schema -isnot [int] -and $Proof.schema -isnot [long]) -or
        ![object]::Equals($Proof.kind,'swypetris-local-release') -or
        ![object]::Equals($Proof.smoke.result,'passed') -or $Proof.smoke.serial -isnot [string] -or
        $Proof.smoke.serial -cnotmatch '^emulator-[0-9]+\z' -or $Proof.smoke.files -isnot [array]) {
        throw 'Invalid private signed runtime record.'
    }
    $files = @(foreach ($entry in $Proof.smoke.files) { Get-ProvenanceFileRecord $entry })
    $digest = [Security.Cryptography.SHA256]::HashData((ConvertTo-ProvenanceJsonBytes $files))
    Get-PublicReleaseRecord $Proof ([Convert]::ToHexString($digest).ToLowerInvariant())
}

function ConvertTo-PublicReleaseBytes {
    param([object]$Proof)
    ConvertTo-ProvenanceJsonBytes (New-PublicReleaseProvenance -Proof $Proof)
}
