# The caller verifies each local observation file and digest. Evaluate that ordered
# history for one channel only. A later label cannot repair a stale receipt.
function Test-ChannelIdentity($Identity, $Expected) {
    if ($Identity.commit -isnot [string] -or $Identity.commit -cnotmatch '^[a-f0-9]{40}\z' -or
        $Identity.version -isnot [string] -or $Identity.version -cnotmatch '^[0-9]+\.[0-9]+\.[0-9]+\z' -or
        ($Identity.versionCode -isnot [long] -and $Identity.versionCode -isnot [int]) -or $Identity.versionCode -le 0 -or
        ![object]::Equals($Identity.package,'ru.itoltec.swypetris')) { return $false }
    foreach ($field in 'apkSha256','certificateSha256') {
        if ($Identity.$field -isnot [string] -or $Identity.$field -cnotmatch '^[a-f0-9]{64}\z') { return $false }
    }
    foreach ($field in 'commit','version','package','apkSha256','certificateSha256') {
        if (![object]::Equals($Identity.$field,$Expected.$field)) { return $false }
    }
    return $Identity.versionCode -eq $Expected.versionCode
}

function Get-ChannelAcceptance {
    param([ValidateSet('GitHub','RuStore',IgnoreCase=$false)][string]$Channel, $Identity, $Reviewed, [object[]]$Records)
    # Missing optional fields in JSON should lead to an incomplete result.
    Set-StrictMode -Version 1.0
    $result = [pscustomobject]@{
        Channel=$Channel; State='Reconcile'; Reconcile=$true; CanPublish=$false
        Reviewed=[object]::Equals($Reviewed,$true); Submitted=$false; Moderation=$false
        Decision=$null; Public=$false
    }
    if (!$Channel -or $null -eq $Records -or !(Test-ChannelIdentity $Identity $Identity)) { return $result }

    if ($Channel -ceq 'GitHub') {
        $allowed = @{ Initial='Draft','Submitted','Public'; Draft='Submitted','Public'; Submitted='Public' }
        $url = "https://github.com/RoyMatus/Swypetris/releases/tag/v$($Identity.version)"
    } else {
        $allowed = @{
            Initial='Draft','Submitted'; Draft='Submitted'; Submitted='Moderation','Approved','Rejected'
            Moderation='Approved','Rejected'; Approved='Public'
        }
        $url = 'https://www.rustore.ru/catalog/app/ru.itoltec.swypetris'
    }
    $previous = 'Initial'
    $remoteId = $null
    $uncertain = $null
    foreach ($record in $Records) {
        if (![object]::Equals($record.channel,$Channel) -or !(Test-ChannelIdentity $record.identity $Identity) -or
            $record.state -isnot [string] -or $record.evidenceSha256 -isnot [string] -or
            ($null -ne $record.apkSha256 -and ![object]::Equals($record.apkSha256,$Identity.apkSha256)) -or
            $record.evidenceSha256 -cnotmatch '^[a-f0-9]{64}\z') { return $result }
        $state = $record.state
        if ($null -ne $record.remoteId -and ($record.remoteId -isnot [string] -or
            $record.remoteId -cnotmatch '^[A-Za-z0-9_-]{1,128}\z' -or ($remoteId -and $remoteId -cne $record.remoteId))) {
            return $result
        }
        if ($uncertain) {
            # Only a new observation can resolve a lost acknowledgement. Never
            # clear a known draft/submission on the strength of an absence claim.
            if (![object]::Equals($record.reconciled,$true) -or $uncertain -ceq $record.evidenceSha256) { return $result }
            $uncertain = $null
            if ($state -ceq 'Absent' -and $previous -ceq 'Initial' -and !$remoteId -and !$record.remoteId) { continue }
        }
        if ($record.remoteId) { $remoteId = $record.remoteId }
        if ($state -cin 'Timeout','Unknown') {
            $uncertain = $record.evidenceSha256
            continue
        }
        if (!$record.remoteId -or $state -cnotin $allowed[$previous]) { return $result }
        if ($state -ceq 'Public' -and (![object]::Equals($record.publicUrl,$url) -or
            ![object]::Equals($record.apkSha256,$Identity.apkSha256))) { return $result }
        if ($state -ceq 'Submitted') { $result.Submitted = $true }
        if ($state -cin 'Approved','Rejected') { $result.Decision = $state }
        $previous = $state
    }
    if ($uncertain) { return $result }
    $result.Reconcile = $false
    $result.Moderation = $previous -ceq 'Moderation'
    $result.Public = $previous -ceq 'Public'
    $result.CanPublish = $previous -ceq 'Initial' -and $result.Reviewed
    $result.State = if ($previous -cne 'Initial') { $previous } elseif ($result.Reviewed) { 'Reviewed' } else { 'NotReviewed' }
    $result
}
