# Local operator receipts are inspected without network, device or publication calls.
Import-Module (Join-Path $PSScriptRoot '../LocalVerification.psm1')
. (Join-Path $PSScriptRoot 'Local-Release.ps1')
. (Join-Path $PSScriptRoot 'Release-Verification.ps1')
. (Join-Path $PSScriptRoot 'ChannelAcceptance.ps1')
. (Join-Path $PSScriptRoot 'ScenarioAcceptance.ps1')

function Read-AcceptanceFile($Directory,$Reference) {
    $relative = $Reference.file
    if ($relative -isnot [string] -or $relative -cnotmatch '^[A-Za-z0-9_][A-Za-z0-9_./-]*\z' -or
        $Reference.sha256 -isnot [string] -or $Reference.sha256 -cnotmatch '^[0-9a-f]{64}\z') { throw 'Invalid release reference.' }
    $path = $Directory
    foreach ($part in $relative.Split('/')) {
        if (!$part -or $part.EndsWith('.')) { throw 'Invalid release path.' }
        $path = Join-Path $path $part
        $item = Get-Item -LiteralPath $path -ErrorAction Stop
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked release evidence.' }
    }
    if ($item.PSIsContainer -or $item.Length -le 0 -or (Get-FileHash -LiteralPath $path -ErrorAction Stop).Hash -ne $Reference.sha256) {
        throw 'Missing or changed release evidence.'
    }
    $item.FullName
}

function Read-AcceptanceRecord($Directory,$Reference) {
    $file = Read-AcceptanceFile $Directory $Reference
    $record = Get-Content -LiteralPath $file -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable -Depth 20 -NoEnumerate -ErrorAction Stop
    if ($record -isnot [Collections.IDictionary]) { throw 'Expected a single release receipt.' }
    $record
}

function Assert-ReleaseManifest([string[]]$Xml,$Identity) {
    $escapedVersion = [regex]::Escape($Identity.version)
    if (@($Xml -cmatch '^\s*E: manifest\s').Count -ne 1 -or @($Xml -cmatch '^\s*E: application\s').Count -ne 1 -or
        @($Xml -cmatch '^\s*A: package="ru\.itoltec\.swypetris"(\s|\z)').Count -ne 1 -or
        @($Xml -cmatch (':versionCode\(0x0101021b\)=' + $Identity.versionCode + '(\s|\z)')).Count -ne 1 -or
        @($Xml -cmatch (':versionName\(0x0101021c\)="' + $escapedVersion + '"(\s|\z)')).Count -ne 1 -or
        ($Xml -match 'android\.permission\.(REQUEST_INSTALL_PACKAGES|INSTALL_PACKAGES|UPDATE_PACKAGES_WITHOUT_USER_ACTION)\b') -or
        (($Xml -match ':debuggable\b|\(0x0101000f\)') -cnotmatch '=false\s*\z')) {
        throw 'Signed APK manifest is incomplete, mismatched, debuggable or requests installation privileges.'
    }
}

function Test-ReceiptIdentity($Actual,$Expected) {
    Test-ChannelIdentity $Actual $Expected
}

function Test-PhysicalReceipt($Directory,$Reference,$Identity) {
    if (!$Reference) { return $false }
    $r=Read-AcceptanceRecord $Directory $Reference
    if (!(Test-ReceiptIdentity $r.identity $Identity) -or ![object]::Equals($r.result,'passed') -or
        $r.fromVersionCode -isnot [long] -or $r.fromVersionCode -le 0 -or $r.fromVersionCode -ge $Identity.versionCode -or
        ![object]::Equals($r.previousSigner,$Identity.certificateSha256) -or !$r.evidence) { return $false }
    foreach ($field in 'physical','launch','update','dataPreserved') {
        if (![object]::Equals($r.$field,$true)) { return $false }
    }
    $null=Read-AcceptanceFile $Directory $r.evidence
    return $true
}

function Get-ReleaseDecision($Directory,$Identity,$Bundle,$Cases,$PublicSha256) {
    if (($Bundle.schema -isnot [int] -and $Bundle.schema -isnot [long]) -or $Bundle.schema -ne 1 -or
        !(Test-ReceiptIdentity $Bundle.identity $Identity)) { throw 'Wrong acceptance identity.' }
    $physical=Test-PhysicalReceipt $Directory $Bundle.physical $Identity
    $pre=$physical -and $Cases.PrePassed
    $result=[ordered]@{Identity=$Identity; Physical=$physical; PrePassed=$pre; MissingScenarios=$Cases.Missing}
    foreach ($name in 'GitHub','RuStore') {
        $reviewed=$false
        $ref=$Bundle.reviews.$name
        if ($ref) {
            $r=Read-AcceptanceRecord $Directory $ref
            if ((Test-ReceiptIdentity $r.identity $Identity) -and [object]::Equals($r.channel,$name) -and
                [object]::Equals($r.authorized,$true) -and [object]::Equals($r.compliance,'passed') -and
                $r.notesSha256 -is [string] -and $r.notesSha256 -cmatch '^[a-f0-9]{64}\z' -and $r.authorization -and $r.report) {
                $null=Read-AcceptanceFile $Directory $r.authorization
                $null=Read-AcceptanceFile $Directory $r.report
                $result["$($name)NotesSha256"]=$r.notesSha256
                $reviewed=$true
            }
        }
        $records=@()
        try {
            if ($Bundle.channels.$name -isnot [array]) { throw 'Missing channel history.' }
            $records=@(foreach ($item in $Bundle.channels.$name) {
                $row=Read-AcceptanceRecord $Directory $item
                $null=Read-AcceptanceFile $Directory @{file=$row.evidenceFile;sha256=$row.evidenceSha256}
                $row
            })
        } catch { $records=@(@{state='Unknown'}) }
        $channel=Get-ChannelAcceptance -Channel $name -Identity $Identity -Reviewed $reviewed -Records $records
        $channel.CanPublish=$channel.CanPublish -and $pre
        $result[$name]=$channel
    }
    $files=$false
    if ($Bundle.published) {
        $p=Read-AcceptanceRecord $Directory $Bundle.published
        $files=[object]::Equals($p.result,'passed') -and [object]::Equals($p.commit,$Identity.commit) -and
            [object]::Equals($p.tag,('v'+$Identity.version)) -and [object]::Equals($p.files.version,$Identity.version) -and
            $p.files.versionCode -is [long] -and $p.files.versionCode -eq $Identity.versionCode -and
            [object]::Equals($p.files.sha256,$Identity.apkSha256) -and [object]::Equals($p.certificateSha256,$Identity.certificateSha256) -and
            [object]::Equals($p.provenance.schema,2L) -and [object]::Equals($p.provenance.sha256,$PublicSha256)
    }
    $result.PublicFiles=$files
    $result.PostPassed=$result.GitHub.Public -and $Cases.PostPassed
    $result.Complete=$pre -and $files -and $result.PostPassed -and $result.GitHub.Reviewed -and
        $result.RuStore.Reviewed -and $result.RuStore.Public
    [pscustomobject]$result
}

function Get-ReleaseAcceptance {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProvenancePath,
        [Parameter(Mandatory)][string]$AcceptancePath,
        [Parameter(Mandatory)][string]$JavaHome,
        [Parameter(Mandatory)][string]$Python
    )
    $ErrorActionPreference='Stop'
    $project=(Resolve-Path "$PSScriptRoot/../..").Path
    $directory=Split-Path -Parent (Resolve-Path -LiteralPath $ProvenancePath).Path
    $proof=Get-Content -Raw -LiteralPath $ProvenancePath | ConvertFrom-Json
    Assert-ReleaseSnapshot $proof $directory
    $bytes=ConvertTo-PublicReleaseBytes $proof
    $publicHash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    $gate=Join-Path $directory 'regression/evidence.json'
    $base=(Get-Content -Raw -LiteralPath $gate | ConvertFrom-Json).base
    $null=Assert-LocalVerificationEvidence -EvidencePath $gate -Project $project -HeadSha $proof.commit -BaseSha $base -RequireFull -Python $Python
    $info=Assert-PublishedReleaseFiles -Directory $directory -Version $proof.version
    $sdk=if ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { Join-Path $env:LOCALAPPDATA 'Android/Sdk' }
    $tools=Get-ChildItem (Join-Path $sdk 'build-tools') -Directory | Where-Object {
        $_.Name -match '^\d+\.\d+\.\d+$' -and (Test-Path (Join-Path $_.FullName 'aapt2.exe'))
    } | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
    if (!$tools) { throw 'Android build-tools required.' }
    foreach ($role in 'app','upload') {
        $name=if ($role -eq 'app') { 'Swypetris.apk' } else { "Swypetris-$($proof.version).aab" }
        $digest=Assert-ReleaseSignature -Artifact (Join-Path $directory $name) -Role $role -Project $project -JavaHome $JavaHome -BuildTools $tools.FullName
        if ($digest -cne $proof.certificates.$role) { throw 'Signed artifact certificate differs from evidence.' }
    }
    $identity=[ordered]@{commit=$proof.commit;version=$proof.version;versionCode=$info.versionCode;package=$proof.package
        apkSha256=$info.sha256;certificateSha256=$proof.certificates.app}
    $xml=@(& (Join-Path $tools.FullName 'aapt2.exe') dump xmltree --file AndroidManifest.xml (Join-Path $directory 'Swypetris.apk'))
    if ($LASTEXITCODE) { throw 'Cannot read signed APK manifest.' }
    Assert-ReleaseManifest $xml $identity
    $root=Split-Path -Parent (Resolve-Path -LiteralPath $AcceptancePath).Path
    $bundle=Get-Content -Raw -LiteralPath $AcceptancePath | ConvertFrom-Json -AsHashtable -Depth 20 -NoEnumerate
    $records=@(foreach ($ref in $bundle.scenarios) { Read-AcceptanceRecord $root $ref })
    $cases=Get-ScenarioAcceptance -Identity $identity -Records $records -Directory $root
    Get-ReleaseDecision $root $identity $bundle $cases $publicHash
}
Export-ModuleMember -Function Get-ReleaseAcceptance
