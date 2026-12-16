[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Project,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string]$Head,
    [Parameter(Mandatory)][string]$Branch,
    [Parameter(Mandatory)][ValidateRange(0, 2147483647)][int]$PullRequestNumber,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [Parameter(Mandatory)]$StartedUtc
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$projectKey = 'RoyMatus_Swypetris'
$apiRoot = 'https://sonarcloud.io/api'

function Get-SonarValue {
    param([Parameter(Mandatory)][string]$Uri, [Parameter(Mandatory)][string]$Token)
    try {
        Invoke-RestMethod -Uri $Uri -Method Get -Headers @{ Authorization = "Bearer $Token" } `
            -TimeoutSec 30 -MaximumRedirection 0 -ErrorAction Stop
    } catch {
        throw 'SonarCloud read failed; no receipt was written.'
    }
}

function ConvertTo-SonarUtc {
    param([Parameter(Mandatory)]$Value, [Parameter(Mandatory)][string]$Field)
    if ($Value -is [DateTimeOffset]) { return $Value.ToUniversalTime() }
    if ($Value -is [datetime]) {
        if ($Value.Kind -eq [DateTimeKind]::Unspecified) { throw "The $Field has no timezone." }
        return ([DateTimeOffset]$Value).ToUniversalTime()
    }
    $text = [string]$Value
    if ($text -notmatch '(?:Z|[+-]\d{2}:?\d{2})$') { throw "The $Field has no timezone." }
    $parsed = [DateTimeOffset]::MinValue
    if (![DateTimeOffset]::TryParse($text, [ref]$parsed)) { throw "The $Field is invalid." }
    $parsed.ToUniversalTime()
}

function Get-OptionalSonarProperty {
    param([Parameter(Mandatory)]$Object, [Parameter(Mandatory)][string]$Name)
    if ($Object -is [Collections.IDictionary]) { return $Object[$Name] }
    return $Object.PSObject.Properties[$Name]?.Value
}

if (($PullRequestNumber -eq 0 -and $Branch -cne 'main') -or
    ($PullRequestNumber -gt 0 -and [string]::IsNullOrWhiteSpace($Branch))) {
    throw 'Branch and pull request identity do not match the requested analysis mode.'
}
$started = ConvertTo-SonarUtc -Value $StartedUtc -Field 'start time'
$projectRoot = (Resolve-Path -LiteralPath $Project).Path
$reportPath = Join-Path $projectRoot 'build/sonar/report-task.txt'
$logPath = Join-Path ([IO.Path]::GetFullPath($OutputDirectory)) 'sonar.log'
if (!(Test-Path -LiteralPath $reportPath -PathType Leaf)) { throw 'Sonar scanner report-task.txt is missing.' }
if (!(Test-Path -LiteralPath $logPath -PathType Leaf)) { throw 'Sonar scanner log is missing.' }

$report = @{}
foreach ($line in Get-Content -LiteralPath $reportPath) {
    if ($line -match '^([^=]+)=(.*)$') { $report[$Matches[1]] = $Matches[2] }
}
if ($report.projectKey -cne $projectKey) { throw 'Sonar scanner project key does not match the Swypetris project.' }
if ($report.serverUrl -cne 'https://sonarcloud.io') { throw 'Sonar scanner server is not the fixed SonarCloud host.' }
if ($report.ceTaskId -notmatch '^[A-Za-z0-9_-]+$') { throw 'Sonar scanner task identity is missing or malformed.' }
if ($report.ceTaskUrl -notmatch '^https://sonarcloud\.io/api/ce/task\?id=' + [regex]::Escape($report.ceTaskId) + '$') {
    throw 'Sonar scanner task URL does not match the fixed host and task identity.'
}
$token = [Environment]::GetEnvironmentVariable('SONAR_TOKEN', 'Process')
if ([string]::IsNullOrWhiteSpace($token)) { throw 'SONAR_TOKEN is required for read-only SonarCloud verification.' }

$encodedProject = [uri]::EscapeDataString($projectKey)
$encodedTask = [uri]::EscapeDataString($report.ceTaskId)
$taskResponse = Get-SonarValue -Uri "$apiRoot/ce/task?id=$encodedTask" -Token $token
$task = $taskResponse.task
if (!$task -or $task.id -cne $report.ceTaskId -or $task.componentKey -cne $projectKey -or $task.status -cne 'SUCCESS') {
    throw 'SonarCloud compute task identity or status is not successful.'
}
if ([string]::IsNullOrWhiteSpace([string]$task.analysisId)) { throw 'SonarCloud compute task has no analysis ID.' }
$submitted = ConvertTo-SonarUtc -Value $task.submittedAt -Field 'task submission time'
if ($submitted -lt $started) { throw 'SonarCloud analysis is not fresh for this verification run.' }
$taskPullRequest = [string](Get-OptionalSonarProperty $task 'pullRequest')
if ($PullRequestNumber -gt 0) {
    if ($taskPullRequest -cne "$PullRequestNumber") {
        throw 'SonarCloud compute task does not match the requested pull request.'
    }
} elseif ($taskPullRequest) {
    throw 'SonarCloud compute task is not a main-branch analysis.'
}

$encodedAnalysis = [uri]::EscapeDataString([string]$task.analysisId)
$gateResponse = Get-SonarValue -Uri "$apiRoot/qualitygates/project_status?analysisId=$encodedAnalysis" -Token $token
if ($gateResponse.projectStatus.status -cne 'OK') { throw 'SonarCloud Quality Gate is not OK.' }

if ($PullRequestNumber -gt 0) {
    $pulls = Get-SonarValue -Uri "$apiRoot/project_pull_requests/list?project=$encodedProject" -Token $token
    $matches = @($pulls.pullRequests | Where-Object { [string]$_.key -ceq "$PullRequestNumber" })
    if ($matches.Count -ne 1) { throw 'SonarCloud pull request analysis is missing or ambiguous.' }
    $analysis = $matches[0]
    if ([string]$analysis.branch -cne $Branch -or [string]$analysis.base -cne 'main' -or
        [string]$analysis.commit.sha -cne $Head) {
        throw 'SonarCloud pull request branch, base, or commit does not match the requested identity.'
    }
    $analysisDate = ConvertTo-SonarUtc -Value $analysis.analysisDate -Field 'pull request analysis time'
    if ($analysisDate -lt $started) { throw 'SonarCloud pull request analysis is not fresh for this verification run.' }
} else {
    $analyses = Get-SonarValue -Uri "$apiRoot/project_analyses/search?project=$encodedProject&branch=main&ps=100" -Token $token
    $matches = @($analyses.analyses | Where-Object { [string]$_.key -ceq [string]$task.analysisId })
    if ($matches.Count -ne 1) { throw 'SonarCloud main analysis is missing or ambiguous.' }
    $analysis = $matches[0]
    if ([string]$analysis.revision -cne $Head) { throw 'SonarCloud main analysis commit does not match the requested head.' }
    $analysisDate = ConvertTo-SonarUtc -Value $analysis.date -Field 'main analysis time'
    if ($analysisDate -lt $started) { throw 'SonarCloud main analysis is not fresh for this verification run.' }
}

$logHash = (Get-FileHash -LiteralPath $logPath -Algorithm SHA256).Hash.ToLowerInvariant()
$receipt = [ordered]@{
    schema = 1
    projectKey = $projectKey
    head = $Head
    branch = $Branch
    pullRequestNumber = $PullRequestNumber
    base = 'main'
    analysisId = [string]$task.analysisId
    taskId = [string]$report.ceTaskId
    status = 'OK'
    logSha256 = $logHash
}
$null = New-Item -ItemType Directory -Path $OutputDirectory -Force
$destination = Join-Path ([IO.Path]::GetFullPath($OutputDirectory)) 'sonar-receipt.json'
$temporary = "$destination.$([guid]::NewGuid().ToString('N')).tmp"
try {
    $receipt | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $temporary -Encoding utf8
    Move-Item -LiteralPath $temporary -Destination $destination -Force
} finally {
    Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue
}
