Import-Module (Join-Path $PSScriptRoot '../Verification.psm1')

# The original checkout may no longer exist. Supply the validator's Kotlin
# inventory from the tested tree without checking it out or executing its code.
$script:validateChild = @'
import io, os, subprocess, sys, tempfile
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import local_verification as gate

project, evidence = map(Path, sys.argv[2:4])
base, tested, pr = sys.argv[4:]
os.environ.update(GIT_NO_LAZY_FETCH='1', GIT_NO_REPLACE_OBJECTS='1', GIT_OPTIONAL_LOCKS='0')

def git(*args, data=None):
    return subprocess.check_output(['git', '-C', str(project), *args], input=data, timeout=60)

if Path(git('rev-parse', '--show-toplevel').decode().strip()).resolve() != project.resolve():
    raise ValueError('Expected the repository root')
if gate.read_object(evidence).get('schema') != 1:
    raise ValueError('An original local report is required')
sources = []
for record in git('ls-tree', '-r', '-z', tested, '--', 'app/src').split(b'\0'):
    if not record.endswith(b'.kt'):
        continue
    metadata, name = record.split(b'\t', 1)
    mode, kind, oid = metadata.split()
    if kind != b'blob' or mode not in (b'100644', b'100755') or b'\\' in name or b':' in name:
        raise ValueError('Unsupported source entry')
    sources.append((name.decode(), oid))

with tempfile.TemporaryDirectory(prefix='swypetris-inventory-') as scratch:
    root = Path(scratch)
    if sources:
        blobs = io.BytesIO(git('cat-file', '--batch', data=b''.join(oid + b'\n' for _, oid in sources)))
        for name, oid in sources:
            target = (root / name).resolve()
            found, kind, size = blobs.readline().split()
            if found != oid or kind != b'blob' or target.exists() or not target.is_relative_to(root.resolve()):
                raise ValueError('Invalid source inventory')
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(blobs.read(int(size)))
            if blobs.read(1) != b'\n':
                raise ValueError('Truncated source blob')
    # Only the read-only historical diff needs Git. The original clean HEAD
    # requirement remains mandatory for the independent final integration gate.
    os.environ.update(GIT_DIR=git('rev-parse', '--absolute-git-dir').decode().strip(), GIT_WORK_TREE=scratch)
    gate.validate(evidence, root, tested, base, check_clean=False, pr_number=int(pr))
print('verified', base, tested)
'@

function Assert-EpicContributions {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][string]$Base,
        [Parameter(Mandatory)][string]$Head,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Contributions,
        [string]$Python = 'python'
    )
    $ErrorActionPreference = 'Stop'
    $gitOptions = @('--no-lazy-fetch','--no-optional-locks','--no-replace-objects')
    $diff = $gitOptions + @('diff-tree','--no-commit-id','--no-abbrev','--no-renames','--raw','-r','-z')
    $paths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $issues = [Collections.Generic.HashSet[long]]::new()
    $previous = $Base
    $context = 'integration'
    try {
        if (!$Contributions.Count -or $Base -cnotmatch '^[a-f0-9]{40}\z' -or $Head -cnotmatch '^[a-f0-9]{40}\z') {
            throw 'Invalid integration range or empty contribution set.'
        }
        foreach ($row in $Contributions) {
            if (($row.Issue -isnot [int] -and $row.Issue -isnot [long]) -or $row.Issue -le 0 -or !$issues.Add($row.Issue)) {
                throw 'Expected unique positive child issue numbers.'
            }
            $context = "issue #$($row.Issue)"
            foreach ($sha in $row.Base,$row.Tested,$row.Integrated) {
                if ($sha -isnot [string] -or $sha -cnotmatch '^[a-f0-9]{40}\z') { throw 'Invalid child commit ID.' }
            }
            if ($row.Base -cnotin @($Base,$previous)) { throw 'Stale original base.' }
            $parents = Invoke-CheckedGit $Project ($gitOptions + @('rev-list','--parents','-1',$row.Integrated))
            if ($parents -cne "$($row.Integrated) $previous") { throw 'Missing or extra integration parent.' }
            if ((Invoke-CheckedGit $Project ($gitOptions + @('cat-file','-t',$row.Tested))) -cne 'commit') {
                throw 'The tested object is not a commit.'
            }
            $null = Invoke-CheckedGit $Project ($gitOptions + @('merge-base','--is-ancestor',$row.Base,$row.Tested))
            # Raw records include both modes, both full object IDs and the exact
            # path. Disable rename heuristics so deletions cannot be hidden.
            $original = Invoke-CheckedGit $Project ($diff + @($row.Base,$row.Tested,'--'))
            $applied = Invoke-CheckedGit $Project ($diff + @($previous,$row.Integrated,'--'))
            if (!$original -or $original.Contains([char]0xfffd) -or
                ![string]::Equals($original,$applied,[StringComparison]::Ordinal)) {
                throw 'Changed paths, modes or blobs differ from the tested contribution.'
            }
            $entries = $original.Split([char]0)
            for ($i=1; $i -lt $entries.Length; $i+=2) {
                if (!$paths.Add($entries[$i])) { throw 'Overlapping child edits require fresh verification.' }
            }

            $path = $row.EvidencePath
            if ($path -isnot [string] -or ![IO.Path]::IsPathFullyQualified($path) -or
                $path -match '^[\\/]{2}|(^|[\\/])\.\.?([\\/]|$)' -or
                [IO.Path]::GetFileName($path) -cne 'evidence.json' -or ![IO.File]::Exists($path)) {
                throw 'Missing original local evidence.json.'
            }
            $pr = $row.PullRequestNumber
            if ($null -eq $pr) { $pr = 0 }
            if (($pr -isnot [int] -and $pr -isnot [long]) -or $pr -lt 0) { throw 'Invalid child PR identity.' }
            $ci = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../ci')).Path
            $result = @(& $Python -I -B -c $script:validateChild $ci $Project $path $row.Base $row.Tested $pr 2>&1)
            if ($LASTEXITCODE -ne 0 -or $result[-1] -cne "verified $($row.Base) $($row.Tested)") {
                throw 'Original local evidence, check scope or bound reports failed validation.'
            }
            $previous = $row.Integrated
        }
        if ($previous -cne $Head) { throw 'The contribution chain does not end at the exact integration head.' }
    } catch {
        throw "Requeue $context and rerun affected checks. $($_.Exception.Message)"
    }
}

Export-ModuleMember -Function Assert-EpicContributions
