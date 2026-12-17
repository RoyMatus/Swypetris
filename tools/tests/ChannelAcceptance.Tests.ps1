BeforeAll {
    . (Join-Path $PSScriptRoot '../release/ChannelAcceptance.ps1')
    function New-Observation($State, $Channel='RuStore') {
        $record = @{
            channel=$Channel; identity=$identity.Clone(); state=$State
            remoteId='123'; evidenceSha256=('f' * 64)
        }
        if ($State -eq 'Public') {
            $record.apkSha256 = $identity.apkSha256
            $record.publicUrl = if ($Channel -eq 'GitHub') {
                'https://github.com/RoyMatus/Swypetris/releases/tag/v1.2.3'
            } else { 'https://www.rustore.ru/catalog/app/ru.itoltec.swypetris' }
        }
        if ($State -in 'Timeout','Unknown','Absent') { $record.Remove('remoteId') }
        $record
    }
    function Assert-Reconciliation($Result) {
        $Result.Reconcile | Should -BeTrue
        $Result.CanPublish | Should -BeFalse
        $Result.Public | Should -BeFalse
    }
}
Describe 'Independent channel observations' {
    BeforeEach {
        $identity = @{
            commit='a' * 40; version='1.2.3'; versionCode=42; package='ru.itoltec.swypetris'
            apkSha256='b' * 64; certificateSha256='c' * 64
        }
        $submitted = New-Observation Submitted
        $moderation = New-Observation Moderation
        $approved = New-Observation Approved
        $storefront = New-Observation Public
        $github = New-Observation Public GitHub
    }
    It 'requires explicit review before the first attempt' {
        (Get-ChannelAcceptance GitHub $identity $false @()).CanPublish | Should -BeFalse
        (Get-ChannelAcceptance GitHub $identity $true @()).CanPublish | Should -BeTrue
        (Get-ChannelAcceptance RuStore $identity $true @()).State | Should -BeExactly Reviewed
        (Get-ChannelAcceptance RuStore $identity 'false' @()).CanPublish | Should -BeFalse
    }
    It 'does not infer approval from a status label, listing or elapsed time' {
        $status = @{channel='RuStore';state='Approved';elapsedHours=1000;version='1.2.3'}
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($submitted,$status))
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($storefront))
        $approved.Remove('evidenceSha256')
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($submitted,$approved))
    }
    It 'keeps submission, moderation, decision and storefront availability distinct' {
        $sent = Get-ChannelAcceptance RuStore $identity $true @($submitted)
        $sent.Submitted | Should -BeTrue
        $sent.CanPublish | Should -BeFalse
        $pending = Get-ChannelAcceptance RuStore $identity $true @($submitted,$moderation)
        $pending.Moderation | Should -BeTrue
        $pending.Decision | Should -BeNullOrEmpty
        $decided = Get-ChannelAcceptance RuStore $identity $true @($submitted,$moderation,$approved)
        $decided.Decision | Should -BeExactly Approved
        $decided.Public | Should -BeFalse
        $decided.CanPublish | Should -BeFalse
        $live = Get-ChannelAcceptance RuStore $identity $true @($submitted,$moderation,$approved,$storefront)
        $live.Public | Should -BeTrue
        $live.Decision | Should -BeExactly Approved
        $live.CanPublish | Should -BeFalse
    }
    It 'does not count a rejected release or a later listing as approval' {
        $rejection = New-Observation Rejected
        $decision = Get-ChannelAcceptance RuStore $identity $true @($submitted,$rejection)
        $decision.Decision | Should -BeExactly Rejected
        $decision.Public | Should -BeFalse
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($submitted,$rejection,$storefront))
    }
    It 'recognizes a public GitHub release independently of store review' {
        $release = Get-ChannelAcceptance GitHub $identity $false @($github)
        $release.Public | Should -BeTrue
        $release.Reviewed | Should -BeFalse
        $release.Decision | Should -BeNullOrEmpty
        $release.CanPublish | Should -BeFalse
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($github))
        Assert-Reconciliation (Get-ChannelAcceptance GitHub $identity $true @((New-Observation Approved GitHub)))
    }
    It 'rejects stale drafts and changes to any exact candidate field' {
        foreach ($field in $identity.Keys) {
            $draft = New-Observation Draft GitHub
            $draft.identity[$field] = 'other'
            Assert-Reconciliation (Get-ChannelAcceptance GitHub $identity $true @($draft))
        }
        $draft = New-Observation Draft GitHub
        (Get-ChannelAcceptance GitHub $identity $true @($draft)).CanPublish | Should -BeFalse
        $github.remoteId = '124'
        Assert-Reconciliation (Get-ChannelAcceptance GitHub $identity $true @($draft,$github))
    }
    It 'requires the expected public destination and observed APK hash' {
        $github.publicUrl += '?redirect'
        Assert-Reconciliation (Get-ChannelAcceptance GitHub $identity $true @($github))
        $storefront.apkSha256 = 'a' * 64
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($submitted,$approved,$storefront))
    }
    It 'blocks a different observed draft APK even if the claimed candidate identity is unchanged' {
        $draft = New-Observation Draft
        $draft.apkSha256 = 'f' * 64
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($draft))
    }
    It 'never authorizes another upload after an ambiguous response carrying a remote ID' {
        $uncertain = New-Observation Unknown
        $uncertain.remoteId = '123'
        $absent = New-Observation Absent
        $absent.reconciled = $true
        $absent.evidenceSha256 = '1' * 64
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($uncertain,$absent))
    }
    It 'holds duplicate uploads, missing IDs, invalid observations and out-of-order states' {
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($submitted,$submitted))
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($moderation,$submitted))
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($null))
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @((New-Observation Other)))
        $submitted.Remove('remoteId')
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($submitted))
    }
    It 'requires explicit reconciliation before trusting the remote outcome of <Ambiguity>' -ForEach @(
        @{Ambiguity='Timeout'},@{Ambiguity='Unknown'}
    ) {
        $uncertain = New-Observation $Ambiguity
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($uncertain))
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($uncertain,$submitted))
        $submitted.reconciled = $true
        $submitted.evidenceSha256 = 'd' * 64
        $found = Get-ChannelAcceptance RuStore $identity $true @($uncertain,$submitted)
        $found.State | Should -BeExactly Submitted
        $found.CanPublish | Should -BeFalse
        $absent = New-Observation Absent
        $absent.reconciled = $true
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($uncertain,$absent))
        $absent.evidenceSha256 = '1' * 64
        (Get-ChannelAcceptance RuStore $identity $true @($uncertain,$absent)).CanPublish | Should -BeTrue
        $draft = New-Observation Draft
        Assert-Reconciliation (Get-ChannelAcceptance RuStore $identity $true @($draft,$uncertain,$absent))
    }
}
