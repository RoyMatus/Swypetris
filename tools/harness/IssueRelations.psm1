Set-StrictMode -Version Latest

function Get-IssueProperty {
    param([Parameter(Mandatory)]$Issue, [Parameter(Mandatory)][string]$Name)
    if ($Issue -is [Collections.IDictionary]) {
        if ($Issue.Contains($Name)) { return $Issue[$Name] }
        return $null
    }
    return $Issue.PSObject.Properties[$Name]?.Value
}

function ConvertTo-StrictIssueNumber {
    param($Value, [Parameter(Mandatory)][string]$Context)
    if ($null -eq $Value -or $Value -is [string] -or $Value -isnot [ValueType] -or $Value -is [bool]) {
        throw "$Context must be an integer."
    }
    try { $number = [int]$Value } catch { throw "$Context must be an integer." }
    if ($Value -is [double] -or $Value -is [single] -or $Value -is [decimal]) {
        if ([decimal]$Value -ne [decimal]$number) { throw "$Context must be an integer." }
    }
    return $number
}

function ConvertTo-IssueNumberList {
    param($Value, [Parameter(Mandatory)][string]$Field, [Parameter(Mandatory)][int]$IssueNumber)
    if ($null -eq $Value) { return @() }
    if ($Value -is [string] -or $Value -isnot [Collections.IEnumerable]) { $items = @($Value) }
    else { $items = @($Value) }
    $result = [Collections.Generic.List[int]]::new()
    foreach ($item in $items) {
        $number = ConvertTo-StrictIssueNumber $item "Issue $IssueNumber $Field entry"
        $result.Add($number)
    }
    return $result.ToArray()
}

function Add-RelationFinding {
    param([Collections.Generic.List[object]]$Findings, [string]$Code, [int]$IssueNumber,
        [Nullable[int]]$RelatedNumber = $null, [string]$Relation = '', [int[]]$Issues = @(),
        [Nullable[int]]$ParentNumber = $null)
    $Findings.Add([pscustomobject]@{
        Code = $Code
        IssueNumber = $IssueNumber
        RelatedNumber = $RelatedNumber
        Relation = $Relation
        Issues = [int[]]@($Issues)
        ParentNumber = $ParentNumber
    })
}

function Get-StrongComponents {
    param([int[]]$Vertices, [object[]]$Edges)
    $adjacency = @{}
    $reverse = @{}
    foreach ($vertex in $Vertices) {
        $adjacency[$vertex] = [Collections.Generic.List[int]]::new()
        $reverse[$vertex] = [Collections.Generic.List[int]]::new()
    }
    foreach ($edge in $Edges) {
        if ($edge.From -eq $edge.To) { continue }
        $adjacency[$edge.From].Add([int]$edge.To)
        $reverse[$edge.To].Add([int]$edge.From)
    }

    $visited = [Collections.Generic.HashSet[int]]::new()
    $finishOrder = [Collections.Generic.List[int]]::new()
    foreach ($start in ($Vertices | Sort-Object -Unique)) {
        if (!$visited.Add([int]$start)) { continue }
        $stack = [Collections.Generic.List[object]]::new()
        $stack.Add([pscustomobject]@{ Node=[int]$start; Next=0 })
        while ($stack.Count) {
            $frame = $stack[$stack.Count - 1]
            $neighbors = $adjacency[$frame.Node]
            if ($frame.Next -lt $neighbors.Count) {
                $next = $neighbors[$frame.Next]
                $frame.Next++
                if ($visited.Add([int]$next)) {
                    $stack.Add([pscustomobject]@{ Node=[int]$next; Next=0 })
                }
            } else {
                $finishOrder.Add([int]$frame.Node)
                $stack.RemoveAt($stack.Count - 1)
            }
        }
    }

    $assigned = [Collections.Generic.HashSet[int]]::new()
    $components = [Collections.Generic.List[int[]]]::new()
    for ($index = $finishOrder.Count - 1; $index -ge 0; $index--) {
        $start = $finishOrder[$index]
        if (!$assigned.Add([int]$start)) { continue }
        $component = [Collections.Generic.List[int]]::new()
        $stack = [Collections.Generic.Stack[int]]::new()
        $stack.Push([int]$start)
        while ($stack.Count) {
            $node = $stack.Pop()
            $component.Add([int]$node)
            foreach ($next in $reverse[$node]) {
                if ($assigned.Add([int]$next)) { $stack.Push([int]$next) }
            }
        }
        $components.Add([int[]]@($component | Sort-Object -Unique))
    }
    return $components.ToArray()
}

function Test-IssueRelations {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Issues)

    $records = [Collections.Generic.List[object]]::new()
    foreach ($issue in $Issues) {
        if ($null -eq $issue) { throw 'Issue relation input cannot contain null entries.' }
        $rawNumber = Get-IssueProperty -Issue $issue -Name 'Number'
        $number = ConvertTo-StrictIssueNumber $rawNumber 'Issue Number'
        $rawParent = Get-IssueProperty -Issue $issue -Name 'ParentIssue'
        $parent = $null
        if ($null -ne $rawParent) {
            $parent = ConvertTo-StrictIssueNumber $rawParent "Issue $number ParentIssue"
        }
        $records.Add([pscustomobject]@{
            Number = $number
            ParentIssue = $parent
            Children = [int[]]@(ConvertTo-IssueNumberList (Get-IssueProperty $issue 'Children') 'Children' $number)
            BlockedBy = [int[]]@(ConvertTo-IssueNumberList (Get-IssueProperty $issue 'BlockedBy') 'BlockedBy' $number)
            Blocking = [int[]]@(ConvertTo-IssueNumberList (Get-IssueProperty $issue 'Blocking') 'Blocking' $number)
        })
    }

    $findings = [Collections.Generic.List[object]]::new()
    $outsideScope = [Collections.Generic.HashSet[int]]::new()
    $groups = @($records | Group-Object Number)
    $allNumbers = [Collections.Generic.HashSet[int]]::new()
    $unique = @{}
    foreach ($group in $groups) {
        $number = [int]$group.Name
        [void]$allNumbers.Add($number)
        if ($group.Count -gt 1) {
            Add-RelationFinding $findings 'DUPLICATE_ISSUE' $number -Relation 'Node' -Issues @($number)
        } else { $unique[$number] = $group.Group[0] }
    }
    $uniqueNumbers = [int[]]@($unique.Keys | ForEach-Object { [int]$_ } | Sort-Object -Unique)

    $parentEdges = [Collections.Generic.List[object]]::new()
    $dependencyEdges = [Collections.Generic.List[object]]::new()
    foreach ($record in $records) {
        $number = [int]$record.Number
        $isUniqueSource = $unique.ContainsKey($number)
        $links = @(
            @{ Relation='ParentIssue'; Targets=@($(if ($null -ne $record.ParentIssue) { [int]$record.ParentIssue })) },
            @{ Relation='Children'; Targets=@($record.Children) },
            @{ Relation='BlockedBy'; Targets=@($record.BlockedBy) },
            @{ Relation='Blocking'; Targets=@($record.Blocking) }
        )
        foreach ($link in $links) {
            $seen = [Collections.Generic.HashSet[int]]::new()
            foreach ($target in $link.Targets) {
                if (!$seen.Add([int]$target)) {
                    Add-RelationFinding $findings 'DUPLICATE_RELATION' $number ([int]$target) $link.Relation
                }
                if ([int]$target -eq $number) {
                    Add-RelationFinding $findings 'SELF_LINK' $number ([int]$target) $link.Relation -Issues @($number)
                }
                if (!$allNumbers.Contains([int]$target)) { [void]$outsideScope.Add([int]$target) }
            }
        }
        if (!$isUniqueSource) { continue }

        if ($null -ne $record.ParentIssue) {
            $parentNumber = [int]$record.ParentIssue
            if ($unique.ContainsKey($parentNumber)) {
                $parentEdges.Add([pscustomobject]@{ From=$parentNumber; To=$number })
                if (@($unique[$parentNumber].Children | Where-Object { $_ -eq $number }).Count -eq 0) {
                    Add-RelationFinding $findings 'PARENT_CHILD_MISSING_CHILD' $number $parentNumber 'ParentIssue'
                }
            }
        }
        foreach ($childNumber in ($record.Children | Select-Object -Unique)) {
            if (!$unique.ContainsKey([int]$childNumber)) { continue }
            $parentEdges.Add([pscustomobject]@{ From=$number; To=[int]$childNumber })
            if ($unique[[int]$childNumber].ParentIssue -ne $number) {
                Add-RelationFinding $findings 'CHILD_MISSING_PARENT' $number ([int]$childNumber) 'Children'
            }
        }
        foreach ($blocker in ($record.BlockedBy | Select-Object -Unique)) {
            if (!$unique.ContainsKey([int]$blocker)) { continue }
            $dependencyEdges.Add([pscustomobject]@{ From=[int]$blocker; To=$number })
            if (@($unique[[int]$blocker].Blocking | Where-Object { $_ -eq $number }).Count -eq 0) {
                Add-RelationFinding $findings 'DEPENDENCY_MISSING_BLOCKING' $number ([int]$blocker) 'BlockedBy'
            }
        }
        foreach ($blocked in ($record.Blocking | Select-Object -Unique)) {
            if (!$unique.ContainsKey([int]$blocked)) { continue }
            $dependencyEdges.Add([pscustomobject]@{ From=$number; To=[int]$blocked })
            if (@($unique[[int]$blocked].BlockedBy | Where-Object { $_ -eq $number }).Count -eq 0) {
                Add-RelationFinding $findings 'DEPENDENCY_MISSING_BLOCKED_BY' $number ([int]$blocked) 'Blocking'
            }
        }

        $children = $record.Children
        for ($i = 0; $i -lt $children.Count; $i++) {
            $earlierNumber = [int]$children[$i]
            if (!$unique.ContainsKey($earlierNumber)) { continue }
            for ($j = $i + 1; $j -lt $children.Count; $j++) {
                $laterNumber = [int]$children[$j]
                if ($earlierNumber -eq $laterNumber -or !$unique.ContainsKey($laterNumber)) { continue }
                $earlier = $unique[$earlierNumber]
                $later = $unique[$laterNumber]
                if (($earlier.BlockedBy -contains $laterNumber) -or ($later.Blocking -contains $earlierNumber)) {
                    Add-RelationFinding $findings 'CHILD_ORDER_CONTRADICTS_DEPENDENCY' $earlierNumber $laterNumber 'ChildrenOrder' `
                        -Issues @($earlierNumber, $laterNumber) -ParentNumber $number
                }
            }
        }
    }

    foreach ($component in @(Get-StrongComponents $uniqueNumbers $parentEdges.ToArray())) {
        if ($component.Count -gt 1) {
            Add-RelationFinding $findings 'PARENT_CHILD_CYCLE' $component[0] $component[1] 'ParentChild' -Issues $component
        }
    }
    foreach ($component in @(Get-StrongComponents $uniqueNumbers $dependencyEdges.ToArray())) {
        if ($component.Count -gt 1) {
            Add-RelationFinding $findings 'DEPENDENCY_CYCLE' $component[0] $component[1] 'Dependency' -Issues $component
        }
    }

    $orderedOutside = [int[]]@($outsideScope | Sort-Object)
    $orderedFindings = [object[]]@($findings | Sort-Object Code, IssueNumber, RelatedNumber, Relation)
    [pscustomobject]@{
        Complete = ($orderedFindings.Count -eq 0 -and $orderedOutside.Count -eq 0)
        Findings = $orderedFindings
        OutsideScope = $orderedOutside
    }
}

Export-ModuleMember -Function Test-IssueRelations
