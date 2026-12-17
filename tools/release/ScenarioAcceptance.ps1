# One direct AndroidJUnitRunner invocation per case. The first log line is
# the exact device-side command, without adb's host or device identifiers.
function Assert-ScenarioRun($Path,$Case,$Argument) {
    $class,$method = $Case.Split('.')
    $class = "ru.itoltec.swypetris.$class"
    $runner = 'ru.itoltec.swypetris.test/androidx.test.runner.AndroidJUnitRunner'
    $command = "am instrument -w -r -e class $class#$method -e $($Argument.Replace('=',' ')) $runner"
    $lines = [IO.File]::ReadAllLines($Path)
    $events = $lines -cmatch '^(INSTRUMENTATION_STATUS_CODE:|INSTRUMENTATION_CODE:|OK \()'
    if ($lines[0] -cne $command -or $events.Count -ne 4 -or
        $events[0] -cne 'INSTRUMENTATION_STATUS_CODE: 1' -or $events[1] -cne 'INSTRUMENTATION_STATUS_CODE: 0' -or
        $events[2] -cnotmatch '^OK \(1 tests?\)$' -or $events[3] -cne 'INSTRUMENTATION_CODE: -1' -or
        ($lines -match '^(INSTRUMENTATION_FAILED|FAILURES!!!)')) {
        throw 'Missing activation, failed, skipped or incomplete scenario.'
    }
    foreach ($field in @("class=$class","test=$method",'numtests=1')) {
        $key = $field.Split('=')[0]
        $values = @($lines -clike "INSTRUMENTATION_STATUS: $key=*")
        if (!$values.Count -or ($values -cne "INSTRUMENTATION_STATUS: $field")) { throw 'Wrong scenario result.' }
    }
}

function Assert-ScenarioImage($Path) {
    $stream = [IO.File]::OpenRead($Path)
    try {
        $header = [byte[]]::new(8)
        if ($stream.Length -lt 33 -or $stream.Read($header,0,8) -ne 8 -or
            [Convert]::ToHexString($header) -cne '89504E470D0A1A0A') { throw 'Invalid PNG export.' }
    } finally { $stream.Dispose() }
}

function Assert-ScenarioExports($Directory,$Record,$Identity) {
    $files = @{}
    foreach ($reference in $Record.files) {
        $path = Read-AcceptanceFile -Directory $Directory -Reference $reference
        $name = [IO.Path]::GetFileName($path)
        if ($files.ContainsKey($name) -or (Get-Item -LiteralPath $path -ErrorAction Stop).Length -le 0) {
            throw 'Duplicate or empty scenario export.'
        }
        $files[$name] = $path
    }
    # Keep these inventories aligned with the actual opt-in exporters.
    $palettes = 'classic','monokai','gruvbox','vscode','dracula','nord','solarized_light','solarized_dark',
        'github_light','tokyo_night','catppuccin','synthwave_84'
    switch ($Record.case.Split('.')[0]) {
        FireworkRenderingTest {
            $frames = @(Import-Csv -LiteralPath $files['manifest.tsv'] -Delimiter ([char]9) -ErrorAction Stop)
            foreach ($prefix in 'round-small','round-large','postcard') {
                foreach ($time in 0,300,755,756,757,1405,1406,1407,2055,2056,2057,2400,4000,4199,4200) {
                    $name = "$prefix-$time.png"
                    $entry = @($frames | Where-Object frame -CEQ $name)
                    if ($entry.Count -ne 1 -or $entry[0].argb_sha256 -cnotmatch '^[a-f0-9]{64}\z' -or
                        [int]$entry[0].width -le 0 -or [int]$entry[0].height -le 0) { throw 'Incomplete frame manifest.' }
                    Assert-ScenarioImage $files[$name]
                }
            }
        }
        MaterialFrameEvidenceTest {
            foreach ($palette in $palettes) {
                if (!$files["$palette-gfx-frames.txt"]) { throw 'Missing material frame statistics.' }
                Assert-ScenarioImage $files["$palette-real-activity.png"]
            }
        }
        MenuFrameEvidenceTest {
            $samples = @(Import-Csv -LiteralPath $files['samples.csv'] -ErrorAction Stop)
            foreach ($round in 1,2) {
                foreach ($palette in $palettes) {
                    $prefix = "round$round-$palette"
                    $entry = @($samples | Where-Object { $_.round -ceq "$round" -and $_.theme -ceq $palette })
                    if ($entry.Count -ne 1 -or $entry[0].gfxFile -cne "$prefix-gfx-frames.txt" -or
                        $entry[0].memoryFile -cne "$prefix-memory.txt" -or !$files[$entry[0].gfxFile] -or
                        !$files[$entry[0].memoryFile]) { throw 'Incomplete menu samples.' }
                }
            }
            if ([IO.File]::ReadAllText($files['lifecycle.txt']).Trim() -cne
                'Background/resume and immediate game/menu roundtrip preserved the same game object and theme=classic.') {
                throw 'No preserved game and theme after menu lifecycle.'
            }
        }
        SignedUpdateScenarioTest {
            $badging = [IO.File]::ReadAllLines($files['fixture-badging.txt'])[0]
            if ($badging -cnotmatch "^package: name='ru\.itoltec\.swypetris' versionCode='([0-9]+)' versionName='([0-9]+\.[0-9]+\.[0-9]+)'" -or
                [long]$Matches[1] -le 0 -or [long]$Matches[1] -ge $Identity.versionCode -or
                [version]$Matches[2] -ge [version]$Identity.version) { throw 'Expected an older compatible fixture.' }
            $certs = @([IO.File]::ReadAllLines($files['fixture-signer.txt']) -cmatch '^Signer #\d+ certificate SHA-256 digest:')
            if ($certs.Count -ne 1 -or $certs[0] -ne "Signer #1 certificate SHA-256 digest: $($Identity.certificateSha256)") {
                throw 'Fixture signer mismatch.'
            }
        }
        default { throw 'Unknown scenario.' }
    }
}

function Get-ScenarioAcceptance {
    param($Identity,[object[]]$Records,[string]$Directory)
    $pre = [ordered]@{
        'FireworkRenderingTest.exportsDeterministicBoundaryFrames' = "fireworkPhase=release-v$($Identity.version.Replace('.','_'))"
        'MaterialFrameEvidenceTest.realActivityFrames' = 'materialFrames=true'
        'MenuFrameEvidenceTest.realMenuFrames' = 'menuFrames=true'
    }
    $post = 'SignedUpdateScenarioTest.liveGitHubDownloadChecksSignerBeforeInstaller'
    $missing = [Collections.Generic.List[string]]::new()
    $postPassed = $false
    foreach ($case in @($pre.Keys) + $post) {
        $argument = if ($case -ceq $post) { "signedUpdateVersion=$($Identity.version)" } else { $pre[$case] }
        try {
            $entries = @($Records | Where-Object { [object]::Equals($_.case,$case) })
            if ($entries.Count -ne 1) { throw 'Missing or duplicate scenario receipt.' }
            $row = $entries[0]
            if (![object]::Equals($row.result,'passed') -or ![object]::Equals($row.argument,$argument)) {
                throw 'Scenario did not pass with the required activation.'
            }
            if (!(Test-ReceiptIdentity $row.identity $Identity)) { throw 'Scenario identity mismatch.' }
            $log = Read-AcceptanceFile -Directory $Directory -Reference $row.log
            Assert-ScenarioRun $log $case $argument
            Assert-ScenarioExports $Directory $row $Identity
            if ($case -ceq $post) { $postPassed = $true }
        } catch {
            if ($case -cne $post) { $missing.Add($case) }
        }
    }
    [pscustomobject]@{PrePassed=($missing.Count -eq 0); PostPassed=$postPassed; Missing=$missing.ToArray()}
}
