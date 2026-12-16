<# Read-only preflight. No build, signing, Git write, credential output or access expansion. #>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$JavaHome,
    [Parameter(Mandatory)][string]$Python,
    [string]$SdkDirectory = (Join-Path $env:LOCALAPPDATA 'Android/Sdk'),
    [switch]$CheckSigning,
    [string]$SigningDirectory = (Join-Path $env:USERPROFILE '.swypetris-signing'))
$ErrorActionPreference = 'Stop'
$project = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
Import-Module (Join-Path $project 'tools/Verification.psm1') -Force
Import-Module (Join-Path $project 'tools/GitHub-Api.psm1') -Force
. (Join-Path $PSScriptRoot 'Release-Verification.ps1')
$interpreters = @(Get-Command -Name $Python -CommandType Application -All -ErrorAction SilentlyContinue)
if (!$interpreters.Count) { throw 'Python application not found. Supply -Python with an installed interpreter.' }
$interpreter = $interpreters[0].Source
if ($IsWindows -and $interpreter -match '\\Microsoft\\WindowsApps\\python(?:3(?:\.\d+)?)?\.exe$') {
    throw 'Windows Store alias selected. Supply -Python with the installed interpreter executable.'
}
$pythonVersion = & $interpreter -c 'import sys; print(sys.version.split()[0]); sys.exit(sys.version_info < (3, 10))'
if ($LASTEXITCODE -ne 0 -or $pythonVersion -notmatch '^\d+\.\d+\.\d+\w*$') { throw 'Python 3.10 or newer is required.' }
$gitVersion = Invoke-CheckedGit $project @('--version')
if ($gitVersion -notmatch '^git version ([0-9][0-9a-zA-Z.-]*)$') { throw 'Unexpected Git version response.' }
$gitVersion = $Matches[1]
$jdk = Resolve-ReleaseJavaHome $JavaHome
$java = @(& (Join-Path $jdk 'bin/java.exe') -version 2>&1) -join ' '
if ($LASTEXITCODE -ne 0) { throw 'Selected Java cannot start.' }
if ($java -notmatch 'version "(21(?:\.\d+)*)"') { throw 'Selected Java must be JDK 21.' }
$javaVersion = $Matches[1]
foreach ($path in @('platform-tools/adb.exe','emulator/emulator.exe')) {
    if (!(Test-Path -LiteralPath (Join-Path $SdkDirectory $path) -PathType Leaf)) { throw "Missing Android SDK tool: $path" }
}
if ($CheckSigning) {
    foreach ($role in @('app','upload')) {
        foreach ($name in @("$role.clixml", "swypetris-$role.p12")) {
            if (!(Test-Path -LiteralPath (Join-Path $SigningDirectory $name) -PathType Leaf)) { throw "Missing private signing file: $name" }
        }
        $credential = Import-Clixml -LiteralPath (Join-Path $SigningDirectory "$role.clixml")
        if ($credential -isnot [pscredential]) { throw 'Signing credential is not a protected PSCredential.' }
        $credential = $null
    }
}
$client = New-GitHubClient 'RoyMatus/Swypetris'
$capabilities = Get-GitHubRepositoryCapabilities $client
$main = Invoke-GitHubRest -Client $client -Method Get -Path 'git/ref/heads/main'
$head = Invoke-CheckedGit $project @('rev-parse','HEAD')
$localMain = Invoke-CheckedGit $project @('rev-parse','refs/remotes/origin/main')
[pscustomobject]@{ head=$head;
    gitVersion=$gitVersion; gitApplications=@(Get-Command git -CommandType Application -All).Count;
    pythonVersion=$pythonVersion; pythonApplications=$interpreters.Count; javaVersion=$javaVersion;
    branch=(Invoke-CheckedGit $project @('branch','--show-current'));
    dirty=[bool](Invoke-CheckedGit $project @('status','--porcelain'));
    remoteMain=$main.object.sha; trackingMain=$localMain;
    trackingMainCurrent=($localMain -ceq $main.object.sha);
    javaReady=$true; pythonReady=$true; sdkReady=$true;
    signingFilesChecked=[bool]$CheckSigning; github=$capabilities }
