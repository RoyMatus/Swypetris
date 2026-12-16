BeforeAll {
    $module = "$PSScriptRoot/../harness/TaskSummary.psm1"
    Import-Module $module -Force
    $example = Get-Content -LiteralPath "$PSScriptRoot/fixtures/harness/standalone-v1.json" -Raw
}
Describe 'Portable task context' {
    BeforeEach { $item = ConvertFrom-Json $example -AsHashtable }
    It 'rejects local summary payloads and private nested data on both boundaries' {
        $item.checks[0].log='C:\private\local.log'
        $item.checks[0].serial='emulator-1234'
        $item.checks[0].os='local'
        { ConvertTo-TaskSummaryJson $item } | Should -Throw
        { ConvertFrom-TaskSummaryJson (ConvertTo-Json $item -Depth 10) } | Should -Throw
    }
    It 'rejects <_> on export and import without echoing private data' -ForEach @(
        'unknown','raw','windows','unix','worker','serial','key','auth','environment','source','controls','encoded',
        'version','script','oversize','nonfinite','self','wrong-parent','repo','wrong-commit','authority','ref','timestamp','duplicate',
        'device-name','environment-path','signing-folder','token-path'
    ) {
        switch ($_) {
            unknown { $item.x=@{value='hidden'} }
            raw { $item.checks[0].reason='Build failed at Example.kt line 42' }
            windows { $item.ownership=@('C:\private\output.txt') }
            unix { $item.ownership=@('/private/home/file.kt') }
            worker { $item.workerId='DESKTOP-private' }
            serial { $item.ownership=@('tools/emulator-5554.ps1') }
            'device-name' { $item.ownership=@('tools/0123456789abcdef.ps1') }
            'environment-path' { $item.ownership=@('tools/JAVA_HOME.txt') }
            'signing-folder' { $item.ownership=@('tools/signing/production.json') }
            'token-path' { $item.ownership=@('tools/glpat-abcdef1234567890.json') }
            key { $item.ownership=@('tools/signing-key.json') }
            auth { $item.branch='codex/41-ghp_privateprivateprivateprivate' }
            environment { $item.decisions=@('JAVA_HOME=private') }
            source { $item.risks=@('function private() {}') }
            controls { $item.ownership=@("tools/name.ps1"+[char]10) }
            encoded { $item.branch='codex/41-private%0Adata' }
            version { $item.schema=2 }
            script { $item.nextStep='$(throw "executed")' }
            oversize { $item.risks=@('a' * 70000) }
            nonfinite { $item.checks[0].durationSeconds='NaN' }
            self { $item.predecessorIds=@($item.snapshotId) }
            'wrong-parent' { $item.parent=41 }
            repo { $item.repository='owner/fork' }
            'wrong-commit' { $item.tested='f00' }
            authority { $item.advisoryOnly=$false }
            ref { $item.branch='codex/41-../escape' }
            timestamp { $item.observedUtc='2099-02-31T12:00:00Z' }
            duplicate { $item.dependencies=@(39,39) }
        }
        { ConvertTo-TaskSummaryJson $item } | Should -Throw '*Invalid portable*'
        { ConvertFrom-TaskSummaryJson (ConvertTo-Json $item -Depth 10) } | Should -Throw '*Invalid portable*'
    }
    It 'rejects a duplicate key and nonstandard JSON' {
        foreach ($json in @($example.Replace('"schema": 1','"schema": 1, "schema": 1'), ($example+' /* comment */'))) {
            { ConvertFrom-TaskSummaryJson $json } | Should -Throw '*Invalid portable*'
        }
    }
    It 'represents an interrupted check and absent commits without inventing evidence or requiring a journal' {
        $item.tested=$null
        $result=ConvertFrom-TaskSummaryJson (ConvertTo-TaskSummaryJson $item)
        $result.tested | Should -BeNullOrEmpty
        $result.checks[0].count | Should -BeNullOrEmpty
        $result.checks[0].outcome | Should -Be Interrupted
        $result.checks[0].reuse | Should -Be Unknown
        $result.parent | Should -BeNullOrEmpty
        $result.advisoryOnly | Should -BeTrue
    }
    It 'generates independent identities, normalizes timestamps and preserves predecessors' {
        $a=New-TaskSummary -Issue 41 -WorkerId worker-1
        $b=New-TaskSummary -Issue 41 -WorkerId worker-1 -PredecessorIds $a.snapshotId
        $a.snapshotId | Should -Not -Be $b.snapshotId
        $b.predecessorIds | Should -Be @($a.snapshotId)
        $b.dirty | Should -BeNullOrEmpty
        $b.observedUtc | Should -Match 'Z$'
        $b.checks.Count | Should -Be 0
    }
    It 'round trips measured check data without synthesizing completion' {
        $check=@{suite='Python';reason='Changed tooling';outcome='Passed';durationSeconds=2.45;count=42;reuse='Reused'}
        $data=New-TaskSummary -Issue 41 -WorkerId worker-1 -Checks @($check) -Dirty $false -Tested ('f'*40)
        $roundtrip=ConvertFrom-TaskSummaryJson (ConvertTo-TaskSummaryJson $data)
        $roundtrip.checks[0].durationSeconds | Should -Be 2.45
        $roundtrip.checks[0].count | Should -Be 42
        $roundtrip.checks[0].reuse | Should -Be Reused
        $roundtrip.dirty | Should -BeFalse
        $roundtrip.nextStep | Should -Be Unknown
    }
    It 'derives a separate epic from identified worker snapshots without merging their proof' {
        $a=New-TaskSummary -Issue 41 -Parent 40 -WorkerId worker-1 -NextStep Verify -Ownership tools/example.ps1
        $b=New-TaskSummary -Issue 42 -Parent 40 -WorkerId worker-2 -NextStep Implement
        $before=ConvertTo-TaskSummaryJson $a
        $epic=New-EpicTaskSummary -Issue 40 -Snapshots @($b,$a)
        $epic.kind | Should -Be Epic
        $epic.sources.snapshotId | Should -Be @($a.snapshotId,$b.snapshotId)
        $epic.sources[0].workerId | Should -Be worker-1
        $epic.sources[0].nextStep | Should -Be Verify
        $epic.checks.Count | Should -Be 0
        $epic.integrated | Should -BeNullOrEmpty
        ConvertTo-TaskSummaryJson $a | Should -BeExactly $before
        { New-EpicTaskSummary -Issue 40 -Snapshots @($a,$a) } | Should -Throw
        { New-EpicTaskSummary -Issue 39 -Snapshots @($a,$b) } | Should -Throw
    }
}
