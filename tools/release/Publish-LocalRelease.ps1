<# Explicit publication only. -WhatIf performs read-only validation and no GitHub writes. #>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$ProvenancePath,
    [Parameter(Mandatory)][string]$NotesFile,
    [string]$AcceptancePath,
    [Parameter(Mandatory)][string]$Python,
    [Parameter(Mandatory)][string]$JavaHome
)
$ErrorActionPreference = 'Stop'
$project = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
Import-Module (Join-Path $project 'tools/GitHub-Api.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ReleaseAcceptance.psm1') -Force
. (Join-Path $PSScriptRoot 'Local-Release.ps1')
. (Join-Path $PSScriptRoot 'Release-Verification.ps1')
$JavaHome = Resolve-ReleaseJavaHome $JavaHome
$proof = Get-Content -LiteralPath $ProvenancePath -Raw | ConvertFrom-Json
Assert-LocalReleaseProvenance $proof $proof.commit $proof.version
$directory = Split-Path -Parent (Resolve-Path -LiteralPath $ProvenancePath).Path
if ([IO.Path]::GetFileName($ProvenancePath) -cne 'local-release-provenance.json') { throw 'Use the original local release provenance filename.' }
$client = New-GitHubClient 'RoyMatus/Swypetris'
Assert-LocalReleaseMain $client $project $proof.commit
if (!$AcceptancePath) { $AcceptancePath = Join-Path $directory 'acceptance.json' }
$acceptance = Get-ReleaseAcceptance -ProvenancePath $ProvenancePath -AcceptancePath $AcceptancePath -JavaHome $JavaHome -Python $Python
$notes = Get-Content -LiteralPath $NotesFile -Raw
if ([string]::IsNullOrWhiteSpace($notes)) { throw 'Release notes must not be empty.' }
$tag = 'v' + $proof.version
$published = Invoke-LocalReleasePublication -Client $client -Project $project -Proof $proof -Directory $directory -Notes $notes -Acceptance $acceptance -WhatIf:$WhatIfPreference
if (!$published) { return }
& (Join-Path $PSScriptRoot 'Verify-PublishedRelease.ps1') -Tag $tag -LocalProvenance -PrivateProof $proof -JavaHome $JavaHome
Write-Output "Published and verified: $($published.html_url)"
