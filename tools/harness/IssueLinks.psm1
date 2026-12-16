Import-Module (Join-Path $PSScriptRoot 'IssueRelations.psm1')

$script:issueLinksRepository = 'RoyMatus/Swypetris'

function Get-IssueLinkValue {
    param([Parameter(Mandatory)]$Object, [Parameter(Mandatory)][string]$Name)
    if ($Object -is [Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $null
    }
    return $Object.PSObject.Properties[$Name]?.Value
}

function ConvertTo-LinkIssueNumber {
    param($Value, [Parameter(Mandatory)][string]$Context)
    if ($null -eq $Value -or $Value -is [string] -or $Value -isnot [ValueType] -or $Value -is [bool]) {
        throw "$Context must be a positive integer."
    }
    try { $number = [int]$Value } catch { throw "$Context must be a positive integer." }
    if (($Value -is [double] -or $Value -is [single] -or $Value -is [decimal]) -and
        [decimal]$Value -ne [decimal]$number) { throw "$Context must be a positive integer." }
    if ($number -le 0) { throw "$Context must be a positive integer." }
    return $number
}

function ConvertTo-LinkNumberArray {
    param($Value, [Parameter(Mandatory)][string]$Context)
    if ($null -eq $Value) { return @() }
    if ($Value -is [string] -or ($Value -isnot [Collections.IEnumerable])) { $items = @($Value) }
    else { $items = @($Value) }
    $result = [Collections.Generic.List[int]]::new()
    foreach ($item in $items) { $result.Add((ConvertTo-LinkIssueNumber $item $Context)) }
    return $result.ToArray()
}

function Add-LinkNumber {
    param([Collections.Generic.List[int]]$List, [int]$Number)
    if (!$List.Contains($Number)) { $List.Add($Number) }
}

function Get-IssueLinkPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Issues,
        [Parameter(Mandatory)][ValidateRange(1, 2147483647)][int]$IssueNumber,
        [Parameter(Mandatory)][Collections.IDictionary]$Intent
    )

    $allowedKeys = @('ParentIssueNumber', 'BlockedByIssueNumbers', 'BlocksIssueNumbers')
    foreach ($key in $Intent.Keys) {
        if ($key -notin $allowedKeys) { throw "Unsupported issue link intent: $key" }
    }

    $rows = @{}
    $nodeIds = @{}
    $databaseIds = @{}
    foreach ($issue in $Issues) {
        if ($null -eq $issue) { throw 'Issue graph cannot contain null rows.' }
        $number = ConvertTo-LinkIssueNumber (Get-IssueLinkValue $issue 'Number') 'Issue number'
        if ($rows.ContainsKey($number)) { throw "Duplicate issue number #$number in the graph." }
        $repository = [string](Get-IssueLinkValue $issue 'Repository')
        if ($repository -cne $script:issueLinksRepository) { throw "Foreign issue repository on #$number." }
        $identity = [string](Get-IssueLinkValue $issue 'Issue')
        if ($identity -cne "$script:issueLinksRepository#$number") { throw "Issue identity conflict for #$number." }
        $nodeId = [string](Get-IssueLinkValue $issue 'NodeId')
        if ([string]::IsNullOrWhiteSpace($nodeId)) { throw "Missing node ID for issue #$number." }
        if ($nodeIds.ContainsKey($nodeId)) { throw "Node ID conflict between issues #$($nodeIds[$nodeId]) and #$number." }
        # REST database IDs already exceed Int32, unlike repository issue numbers.
        $databaseId = Get-IssueLinkValue $issue 'DatabaseId'
        if (($databaseId -isnot [long] -and $databaseId -isnot [int]) -or $databaseId -le 0) {
            throw "REST ID for issue #$number must be a positive integer."
        }
        $databaseId = [long]$databaseId
        if ($databaseIds.ContainsKey($databaseId)) { throw "REST ID conflict between issues #$($databaseIds[$databaseId]) and #$number." }
        $nodeIds[$nodeId] = $number
        $databaseIds[$databaseId] = $number

        $parentRaw = Get-IssueLinkValue $issue 'ParentIssue'
        $parent = if ($null -eq $parentRaw) { $null } else {
            ConvertTo-LinkIssueNumber $parentRaw "Parent issue for #$number"
        }
        $rows[$number] = [pscustomobject]@{
            Number = $number
            ParentIssue = $parent
            Children = [int[]]@(ConvertTo-LinkNumberArray (Get-IssueLinkValue $issue 'Children') "Children of #$number")
            BlockedBy = [int[]]@(ConvertTo-LinkNumberArray (Get-IssueLinkValue $issue 'BlockedBy') "BlockedBy for #$number")
            Blocking = [int[]]@(ConvertTo-LinkNumberArray (Get-IssueLinkValue $issue 'Blocking') "Blocking for #$number")
            DatabaseId = $databaseId
        }
    }
    if (!$rows.ContainsKey($IssueNumber)) { throw "Target issue #$IssueNumber is missing from the graph." }

    $graphRows = @($rows.Values | ForEach-Object {
        [pscustomobject]@{ Number=$_.Number; ParentIssue=$_.ParentIssue; Children=$_.Children;
            BlockedBy=$_.BlockedBy; Blocking=$_.Blocking }
    })
    $existingValidation = Test-IssueRelations -Issues $graphRows
    if (!$existingValidation.Complete) {
        $codes = @($existingValidation.Findings | ForEach-Object Code)
        if ($existingValidation.OutsideScope.Count) { $codes += 'OUTSIDE_SCOPE' }
        throw "Issue graph is not a complete reciprocal graph: $($codes -join ', ')."
    }

    $parentRequested = $Intent.Contains('ParentIssueNumber')
    $blockedByRequested = if ($Intent.Contains('BlockedByIssueNumbers')) {
        ConvertTo-LinkNumberArray $Intent['BlockedByIssueNumbers'] 'BlockedByIssueNumbers'
    } else { [int[]]@() }
    $blocksRequested = if ($Intent.Contains('BlocksIssueNumbers')) {
        ConvertTo-LinkNumberArray $Intent['BlocksIssueNumbers'] 'BlocksIssueNumbers'
    } else { [int[]]@() }

    $candidate = @{}
    foreach ($number in $rows.Keys) {
        $row = $rows[$number]
        $candidate[$number] = [pscustomobject]@{
            Number = $row.Number
            ParentIssue = $row.ParentIssue
            Children = [Collections.Generic.List[int]]::new()
            BlockedBy = [Collections.Generic.List[int]]::new()
            Blocking = [Collections.Generic.List[int]]::new()
        }
        foreach ($child in $row.Children) { $candidate[$number].Children.Add([int]$child) }
        foreach ($blocker in $row.BlockedBy) { $candidate[$number].BlockedBy.Add([int]$blocker) }
        foreach ($blocked in $row.Blocking) { $candidate[$number].Blocking.Add([int]$blocked) }
    }

    $operations = [Collections.Generic.List[object]]::new()
    $target = $candidate[$IssueNumber]
    if ($parentRequested) {
        $parentNumber = ConvertTo-LinkIssueNumber $Intent['ParentIssueNumber'] 'ParentIssueNumber'
        if ($parentNumber -eq $IssueNumber) { throw 'An issue cannot be its own parent.' }
        if (!$rows.ContainsKey($parentNumber)) { throw "Parent issue #$parentNumber is missing from the graph." }
        if ($null -ne $target.ParentIssue -and $target.ParentIssue -ne $parentNumber) {
            throw "Issue #$IssueNumber already has parent #$($target.ParentIssue); reparenting is not supported."
        }
        if ($null -eq $target.ParentIssue) {
            $target.ParentIssue = $parentNumber
            Add-LinkNumber $candidate[$parentNumber].Children $IssueNumber
            $operations.Add([pscustomobject]@{
                Kind = 'Parent'
                Path = "issues/$parentNumber/sub_issues"
                Body = @{ sub_issue_id = $rows[$IssueNumber].DatabaseId }
            })
        }
    }

    $blockedByUnique = [Collections.Generic.HashSet[int]]::new()
    foreach ($number in $blockedByRequested) {
        if ($number -eq $IssueNumber) { throw 'An issue cannot block itself.' }
        if (!$rows.ContainsKey($number)) { throw "Blocked-by issue #$number is missing from the graph." }
        if (!$blockedByUnique.Add($number)) { continue }
        if (!$target.BlockedBy.Contains($number)) {
            $target.BlockedBy.Add($number)
            Add-LinkNumber $candidate[$number].Blocking $IssueNumber
            $operations.Add([pscustomobject]@{
                Kind = 'Dependency'
                Path = "issues/$IssueNumber/dependencies/blocked_by"
                Body = @{ issue_id = $rows[$number].DatabaseId }
            })
        }
    }

    $blocksUnique = [Collections.Generic.HashSet[int]]::new()
    foreach ($number in $blocksRequested) {
        if ($number -eq $IssueNumber) { throw 'An issue cannot block itself.' }
        if (!$rows.ContainsKey($number)) { throw "Blocked issue #$number is missing from the graph." }
        if (!$blocksUnique.Add($number)) { continue }
        if (!$target.Blocking.Contains($number)) {
            $target.Blocking.Add($number)
            Add-LinkNumber $candidate[$number].BlockedBy $IssueNumber
            $operations.Add([pscustomobject]@{
                Kind = 'Dependency'
                Path = "issues/$number/dependencies/blocked_by"
                Body = @{ issue_id = $rows[$IssueNumber].DatabaseId }
            })
        }
    }

    $candidateRows = @($candidate.Values | ForEach-Object {
        [pscustomobject]@{ Number=$_.Number; ParentIssue=$_.ParentIssue; Children=[int[]]$_.Children.ToArray();
            BlockedBy=[int[]]$_.BlockedBy.ToArray(); Blocking=[int[]]$_.Blocking.ToArray() }
    })
    $validation = Test-IssueRelations -Issues $candidateRows
    if (!$validation.Complete) {
        $codes = @($validation.Findings | ForEach-Object Code)
        if ($validation.OutsideScope.Count) { $codes += 'OUTSIDE_SCOPE' }
        throw "Proposed issue links are invalid: $($codes -join ', ')."
    }

    foreach ($operation in $operations) { Write-Output $operation }
}

Export-ModuleMember -Function Get-IssueLinkPlan
