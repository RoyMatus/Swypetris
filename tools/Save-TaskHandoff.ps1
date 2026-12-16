<# Save a reviewed New-TaskSummary or New-EpicTaskSummary object to a private per-host directory.
   Use -Root or SWYPETRIS_HANDOFF_ROOT. No provider API, Git or remote acknowledgement. #>
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)]$Snapshot, [string]$Root=$env:SWYPETRIS_HANDOFF_ROOT)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'harness/HandoffStore.psm1')
$options = @{WhatIf=[bool]$WhatIfPreference}
if ($PSBoundParameters.ContainsKey('Confirm')) { $options.Confirm = $PSBoundParameters.Confirm }
Publish-TaskHandoff -Snapshot $Snapshot -Root $Root @options
