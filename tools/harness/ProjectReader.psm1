Import-Module (Join-Path $PSScriptRoot '../GitHub-Api.psm1')

$projectQuery = @'
query VerifiedIssueProject($number: Int!, $after: String) {
  user(login: "RoyMatus") {
    login
    projectV2(number: 7) {
      id number title url
      fields(first: 100) {
        pageInfo { hasNextPage }
        nodes {
          ... on ProjectV2FieldCommon { id name dataType }
          ... on ProjectV2SingleSelectField { options { id name } }
        }
      }
      views(first: 100) {
        pageInfo { hasNextPage }
        nodes { number name filter }
      }
    }
  }
  repository(owner: "RoyMatus", name: "Swypetris") {
    nameWithOwner
    issue(number: $number) {
      id number
      projectItems(first: 100, after: $after, includeArchived: true) {
        pageInfo { hasNextPage endCursor }
        nodes {
          id type isArchived
          project { id number }
          content { ... on Issue { id number repository { nameWithOwner } } }
          fieldValues(first: 100) {
            pageInfo { hasNextPage }
            nodes {
              __typename
              ... on ProjectV2ItemFieldSingleSelectValue {
                name optionId
                field { ... on ProjectV2FieldCommon { id name } }
              }
            }
          }
        }
      }
    }
  }
}
'@

function Stop-ProjectAccess($Client) {
    $message = 'ProjectAccessError: GitHub Project RoyMatus/7 is inaccessible. Check the current Project permissions.'
    $Client | Add-Member -NotePropertyName ProjectAccessError -NotePropertyValue $message -Force
    throw $message
}

function Assert-ProjectConnection($Connection, $Name, [switch]$Paged) {
    if ($Connection.nodes -isnot [array] -or $Connection.pageInfo.hasNextPage -isnot [bool] -or
        (!$Paged -and $Connection.pageInfo.hasNextPage) -or $Connection.nodes -contains $null) {
        throw "Incomplete GitHub Project connection: $Name."
    }
}

function Assert-ProjectFields($Project, $Item) {
    $views = [Collections.Generic.HashSet[int]]::new()
    foreach ($view in $Project.views.nodes) {
        if (!$view.name -or !$view.number -or !$views.Add($view.number)) { throw 'Invalid or duplicate GitHub Project view.' }
    }
    $fields = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($field in $Project.fields.nodes) {
        if (!$field.id -or !$field.name -or !$field.dataType -or !$fields.TryAdd($field.id, $field)) {
            throw 'Invalid or duplicate GitHub Project field definition.'
        }
        if ($field.dataType -cne 'SINGLE_SELECT') { continue }
        if ($field.options -isnot [array]) { throw 'Incomplete GitHub Project options.' }
        $options = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($option in $field.options) {
            if (!$option.id -or !$option.name -or !$options.Add($option.id)) { throw 'Invalid or duplicate GitHub Project option.' }
        }
    }
    $values = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($value in $Item.fieldValues.nodes) {
        if ($value.__typename -cne 'ProjectV2ItemFieldSingleSelectValue') { continue }
        if (!$value.field.id -or !$values.Add($value.field.id)) { throw 'Invalid or duplicate GitHub Project value.' }
        $field = $fields[$value.field.id]
        if ($field.dataType -cne 'SINGLE_SELECT' -or $field.name -cne $value.field.name -or
            !($field.options | Where-Object { $_.id -ceq $value.optionId -and $_.name -ceq $value.name })) {
            throw 'GitHub Project value does not match its field and option.'
        }
    }
}

function Get-VerifiedIssueProject {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Client,
        [Parameter(Mandatory)][ValidateRange(1,2147483647)][int]$IssueNumber,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$IssueId
    )
    if ($Client.ProjectAccessError) { throw $Client.ProjectAccessError }
    if ($Client.Repository -cne 'RoyMatus/Swypetris') { throw 'Unexpected Project client repository.' }
    $projectId = 'PVT_kwHOAPYCks4Bk5rX'
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $cursors = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $after = $null
    $membership = $null
    $foreignSeven = $false
    do {
        try {
            $data = Invoke-GitHubGraphQL -Client $Client -Query $projectQuery -Variables @{number=$IssueNumber;after=$after}
        } catch {
            if ($_.Exception.Message -match '\b(INSUFFICIENT_SCOPES|FORBIDDEN|Resource not accessible by integration)\b' -and
                $_.Exception.Message -notmatch 'rate limit') {
                Stop-ProjectAccess $Client
            }
            throw
        }
        if ($data.user.login -cne 'RoyMatus') { throw 'Unexpected GitHub Project owner.' }
        $project = $data.user.projectV2
        if ($null -eq $project) { Stop-ProjectAccess $Client }
        if ($project.id -cne $projectId -or $project.number -ne 7 -or
            $project.url -cne 'https://github.com/users/RoyMatus/projects/7') {
            throw 'Unexpected GitHub Project identity.'
        }
        Assert-ProjectConnection $project.fields 'fields'
        Assert-ProjectConnection $project.views 'views'
        $issue = $data.repository.issue
        if ($data.repository.nameWithOwner -cne $Client.Repository -or $issue.id -cne $IssueId -or $issue.number -ne $IssueNumber) {
            throw 'Unexpected GitHub Project issue identity.'
        }
        $items = $issue.projectItems
        Assert-ProjectConnection $items 'projectItems' -Paged
        foreach ($item in $items.nodes) {
            if (!$item.id -or $item.type -cne 'ISSUE' -or $item.isArchived -isnot [bool] -or
                !$item.project.id -or !$item.project.number -or $item.content.id -cne $IssueId -or
                $item.content.number -ne $IssueNumber -or $item.content.repository.nameWithOwner -cne $Client.Repository) {
                throw 'Unexpected or redacted GitHub Project item identity.'
            }
            if (!$seen.Add($item.id)) { throw 'Duplicate GitHub Project item.' }
            Assert-ProjectConnection $item.fieldValues 'fieldValues'
            if ($item.project.id -cne $projectId) {
                if ($item.project.number -eq 7) { $foreignSeven = $true }
                continue
            }
            if ($item.project.number -ne 7) { throw 'GitHub Project item number mismatch.' }
            if ($membership) { throw 'Duplicate membership in the Swypetris Project.' }
            $membership = $item
        }
        $after = $items.pageInfo.endCursor
        if ($items.pageInfo.hasNextPage -and ([string]::IsNullOrWhiteSpace($after) -or !$cursors.Add($after))) {
            throw 'Invalid or repeated GitHub Project pagination cursor.'
        }
    } while ($items.pageInfo.hasNextPage)
    if (!$membership -and $foreignSeven) { throw 'Only a foreign Project numbered 7 was found.' }
    Assert-ProjectFields $project $membership
    [pscustomobject]@{
        Project=[pscustomobject]@{id=$project.id;number=$project.number;title=$project.title;url=$project.url}
        Fields=$project.fields.nodes
        Views=$project.views.nodes
        Item=$membership
    }
}

Export-ModuleMember -Function Get-VerifiedIssueProject
