BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../harness/EpicContributions.psm1') -Force
    $repo = (New-Item -ItemType Directory -Path (Join-Path $TestDrive 'contribution history')).FullName
    function Invoke-FixtureGit {
        $output = & git -C $repo -c user.name=Fixture -c user.email=fixture@example.invalid @args
        if ($LASTEXITCODE) { throw "Git fixture setup failed: $args" }
        $output
    }
    function New-FixtureCommit($Parent, [hashtable]$Changes, $Message, $SecondParent) {
        $options = @()
        if ($Parent) {
            Invoke-FixtureGit read-tree $Parent
            $options += @('-p',$Parent)
        } else { Invoke-FixtureGit read-tree --empty }
        if ($SecondParent) { $options += @('-p',$SecondParent) }
        foreach ($entry in $Changes.GetEnumerator()) {
            if ($null -eq $entry.Value) {
                Invoke-FixtureGit update-index --force-remove -- $entry.Key
            } else {
                $blob = $entry.Value | & git -C $repo hash-object -w --stdin
                if ($LASTEXITCODE) { throw 'Could not create fixture blob.' }
                $mode = if ($Message -eq 'changed mode') { '100755' } else { '100644' }
                Invoke-FixtureGit update-index --add --cacheinfo "$mode,$blob,$($entry.Key)"
            }
        }
        $tree = Invoke-FixtureGit write-tree
        Invoke-FixtureGit commit-tree $tree @options -m $Message
    }
    function New-Child($Issue,$Source,$Tested,$Integrated) {
        $folder = New-Item -ItemType Directory -Path (Join-Path $TestDrive ([guid]::NewGuid().ToString('N')))
        $path = Join-Path $folder 'evidence.json'
        $log = Join-Path $folder 'whitespace.log'
        Set-Content -LiteralPath $log 'whitespace passed'
        @{
            schema=1; platform='Windows'; result='passed'; mode='PR'; head=$Tested; base=$Source
            selection=@{mode='none';android='';jvm='';github_scripts='false';release_scripts='false';ci_scripts='false';windows_release_tools='false'}
            checks=@(@{name='whitespace';log='whitespace.log';result='passed';durationSeconds=1})
            files=@{'whitespace.log'=(Get-FileHash -LiteralPath $log -Algorithm SHA256).Hash.ToLowerInvariant()}
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $path
        [pscustomobject]@{Issue=$Issue; Base=$Source; Tested=$Tested; Integrated=$Integrated; EvidencePath=$path}
    }

    $null = Invoke-FixtureGit init -b main
    $old = New-FixtureCommit $null @{'remove.md'='obsolete'} 'old'
    $base = New-FixtureCommit $old @{'note.md'='base'; 'app/src/main/java/Example.kt'='class Example'} 'base'
    $draft = New-FixtureCommit $base @{'first note.md'='draft'} 'draft'
    $testedA = New-FixtureCommit $draft @{'first note.md'='ready'} 'tested A'
    $squash = New-FixtureCommit $base @{'first note.md'='ready'} 'squashed A'
    $edits = @{'note.md'='second';'remove.md'=$null}
    $testedB = New-FixtureCommit $base $edits 'tested B'
    $integrated = New-FixtureCommit $squash $edits 'rebased B'
}

AfterAll {
    # Pester's Windows TestDrive cleanup cannot delete read-only Git objects.
    if ($IsWindows -and $repo -eq (Join-Path $TestDrive 'contribution history')) {
        Get-ChildItem -LiteralPath (Join-Path $repo '.git/objects') -File -Force -Recurse |
            ForEach-Object { $_.IsReadOnly = $false }
    }
}

Describe 'Retained child evidence and exact integration contributions' {
    BeforeEach {
        $a = New-Child 10 $base $testedA $squash
        $b = New-Child 11 $base $testedB $integrated
        $request = @{Project=$repo; Base=$base; Head=$integrated; Contributions=@($a,$b)}
        if ($env:SWYPETRIS_TEST_PYTHON) { $request.Python = $env:SWYPETRIS_TEST_PYTHON }
    }
    It 'accepts disjoint squash and rebase with the original child reports and leaves the index untouched' {
        $before = Get-FileHash (Join-Path $repo '.git/index')
        Assert-EpicContributions @request | Should -BeNullOrEmpty
        (Get-FileHash (Join-Path $repo '.git/index')).Hash | Should -Be $before.Hash
    }
    It 'also accepts a child tested on its immediately preceding integration' {
        $request.Contributions[1] = New-Child 11 $squash $integrated $integrated
        $request.Contributions[1] | Add-Member -NotePropertyName PullRequestNumber -NotePropertyValue 12
        Assert-EpicContributions @request | Should -BeNullOrEmpty
    }
    It 'rejects a silent successful interpreter without evidence validation' {
        $silent = Join-Path $TestDrive 'silent.ps1'
        Set-Content -LiteralPath $silent 'exit 0'
        { Assert-EpicContributions @request -Python $silent } | Should -Throw '*requeue*affected checks*'
    }
    It 'requires affected checks after <_>' -ForEach @('dropped deletion','extra change','reverted edit','wrong content','changed mode','unreported commit','merge parent','overlap') {
        $parentCommit = $squash
        $changes = $edits.Clone()
        $secondParent = $null
        $scenario = $_
        switch ($scenario) {
            'dropped deletion' { $changes.Remove('remove.md') }
            'extra change' { $changes['unrelated.md']='unexpected' }
            'reverted edit' { $changes['first note.md']=$null }
            'wrong content' { $changes['note.md']='rewritten' }
            'unreported commit' { $parentCommit=New-FixtureCommit $squash @{} 'unreported' }
            'merge parent' { $secondParent=$testedB }
            'overlap' { $changes['first note.md']='another edit' }
        }
        $other = New-FixtureCommit $parentCommit $changes $scenario $secondParent
        $request.Head = $other
        $b.Integrated = $other
        if ($scenario -eq 'overlap') { $request.Contributions[1] = New-Child 11 $squash $other $other }
        { Assert-EpicContributions @request } | Should -Throw '*requeue*affected checks*'
    }
    It 'rejects <_> even when the stated head descends from the common base' -ForEach @(
        'stale base','absent commit','duplicate issue','missing last child','wrong order','foreign branch','empty child'
    ) {
        switch ($_) {
            'stale base' { $request.Contributions[1]=New-Child 11 $old $testedB $integrated }
            'absent commit' { $b.Tested='b'*40 }
            'duplicate issue' { $b.Issue=$a.Issue }
            'missing last child' { $request.Contributions=@($a) }
            'wrong order' { $request.Contributions=@($b,$a) }
            'foreign branch' {
                $foreign = New-FixtureCommit $old $edits 'same result on foreign history'
                $request.Contributions[1]=New-Child 11 $base $foreign $integrated
            }
            'empty child' {
                $request.Head=New-FixtureCommit $squash @{} 'empty'
                $request.Contributions[1]=New-Child 11 $squash $request.Head $request.Head
            }
        }
        { Assert-EpicContributions @request } | Should -Throw '*requeue*affected checks*'
    }
    It 'rejects retained evidence with <_>' -ForEach @(
        'missing document','relative path','corrupt log','failed result','unverified Full','promoted report',
        'wrong head','wrong base','missing logs','failed stage','omitted stage','unbound file'
    ) {
        $path = $a.EvidencePath
        $doc = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
        switch ($_) {
            'missing document' { $a.EvidencePath = Join-Path $TestDrive 'missing/evidence.json' }
            'relative path' { $a.EvidencePath = 'evidence.json' }
            'corrupt log' { Set-Content (Join-Path (Split-Path $path) 'whitespace.log') 'tampered' }
            'failed result' { $doc.result='failed' }
            'unverified Full' { $doc.mode='Full' }
            'promoted report' { $doc.schema=2 }
            'wrong head' { $doc.head=$squash }
            'wrong base' { $doc.base=$old }
            'missing logs' { $doc.files=@{} }
            'failed stage' { $doc.checks[0].result='failed' }
            'omitted stage' { $doc.checks=@() }
            'unbound file' { Set-Content (Join-Path (Split-Path $path) 'extra.log') 'unbound' }
        }
        $doc | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $path
        { Assert-EpicContributions @request } | Should -Throw '*requeue*affected checks*'
    }
}
