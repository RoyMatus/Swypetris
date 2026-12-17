<#
.SYNOPSIS
Shows read-only coordination and local verification advice. Never authorizes writes.
.EXAMPLE
./tools/Get-TaskGuidance.ps1 -Number 345 -Json
.EXAMPLE
./tools/Get-TaskGuidance.ps1 357 -Offline -HandoffFile D:/private/worker.json
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory,Position=0)][Alias('IssueNumber','EpicNumber')][ValidateRange(1,1000000)][int]$Number,
    [switch]$Offline, [switch]$SkipProject, [switch]$Json,
    [string]$HandoffRoot, [string[]]$HandoffFile, [string]$EvidencePath, [string]$ProfilePath,
    [string]$AcceptancePath, [string]$ProvenancePath, [string]$Python='python',
    [ValidateRange(1,8760)][int]$MaxAgeHours=24
)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'harness/TaskGuidance.psm1')
$options=@{}
foreach ($key in $PSBoundParameters.Keys) {
    if ($key -ne 'Json') { $options[$key]=$PSBoundParameters[$key] }
}
$advice=Get-TaskGuidance @options
if ($Json) {
    ConvertTo-Json -InputObject $advice -Depth 20 -Compress -WarningAction Stop
} else {
    $work=$advice.coordination
    "#$Number $($work.state) | $($advice.git.mode) | Next $($work.next)"
    foreach ($task in $work.tasks) {
        $blocked=if ($task.blockers.Count) { " (blocked by $($task.blockers -join ', '))" }
        "  #$($task.number) $($task.state)$blocked -> $($task.action)"
    }
    "Checks $($advice.checks.state) | $($advice.checks.stages -join ', ')"
    "GitHub $($advice.release.gitHub) | RuStore $($advice.release.ruStore)"
    if ($advice.gaps.Count) { "Review $($advice.gaps -join ', ')" }
}
