BeforeAll {
    $moduleRoot = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'harness')
    Copy-Item (Join-Path $PSScriptRoot '../harness/ProjectReader.psm1') $moduleRoot
    'function Invoke-GitHubGraphQL($Client,$Query,$Variables) { throw "Unexpected GraphQL call" }' |
        Set-Content (Join-Path $TestDrive 'GitHub-Api.psm1')
    $reader = Import-Module (Join-Path $moduleRoot 'ProjectReader.psm1') -PassThru

    function New-ReaderPage {
        $project = @{
            id='PVT_kwHOAPYCks4Bk5rX'; number=7; title='Board'; url='https://github.com/users/RoyMatus/projects/7'
            fields=@{pageInfo=@{hasNextPage=$false};nodes=@(
                @{id='field-title';name='Title';dataType='TITLE'}
                @{id='status';name='Status';dataType='SINGLE_SELECT';options=@(@{id='queued';name='Backlog'})}
            )}
            views=@{pageInfo=@{hasNextPage=$false};nodes=@(@{number=2;name='Tasks';filter='is:open'})}
        }
        $item = @{
            id='membership';type='ISSUE';isArchived=$false
            project=@{id=$project.id;number=7}
            content=@{id='issue';number=350;repository=@{nameWithOwner='RoyMatus/Swypetris'}}
            fieldValues=@{pageInfo=@{hasNextPage=$false};nodes=@(
                @{__typename='ProjectV2ItemFieldTextValue'}
                @{__typename='ProjectV2ItemFieldSingleSelectValue';name='Backlog';optionId='queued';field=@{id='status';name='Status'}}
            )}
        }
        @{
            user=@{login='RoyMatus';projectV2=$project}
            repository=@{nameWithOwner='RoyMatus/Swypetris';issue=@{id='issue';number=350
                projectItems=@{nodes=@($item);pageInfo=@{hasNextPage=$false;endCursor=$null}}
            }}
        }
    }
}

AfterAll { Remove-Module -ModuleInfo $reader -Force }

Describe 'Verified Swypetris Project membership' {
    BeforeEach {
        $page = New-ReaderPage
        $board = $page.user.projectV2
        $items = $page.repository.issue.projectItems
        $item = $items.nodes[0]
        $client = [pscustomobject]@{
            Repository='RoyMatus/Swypetris';Pages=@($page);Requests=[Collections.Generic.List[object]]::new()
        }
        $arguments = @{Client=$client; IssueNumber=350; IssueId='issue'}
        Mock Invoke-GitHubGraphQL -ModuleName ProjectReader {
            param($Client,$Query,$Variables)
            $Client.Requests.Add(@{query=$Query;variables=$Variables})
            $reply = $Client.Pages[$Client.Requests.Count-1]
            if ($reply -is [string]) { throw $reply }
            if (!$reply) { throw 'Unexpected extra request' }
            $reply
        }
    }
    It 'reads archived membership on a later page with all fields and view filters' {
        $items.nodes = @()
        $items.pageInfo = @{hasNextPage=$true;endCursor='next'}
        $second = New-ReaderPage
        $second.repository.issue.projectItems.nodes[0].isArchived = $true
        $client.Pages += $second
        $found = Get-VerifiedIssueProject @arguments
        $found.Project.id | Should -BeExactly $board.id
        $found.Fields.name | Should -Be @('Title','Status')
        $found.Fields[1].options[0].id | Should -BeExactly 'queued'
        $found.Views[0].filter | Should -BeExactly 'is:open'
        $found.Item.id | Should -BeExactly 'membership'
        $found.Item.isArchived | Should -BeTrue
        $found.Item.fieldValues.nodes[1].name | Should -BeExactly 'Backlog'
        $client.Requests.Count | Should -Be 2
        $client.Requests[0].query | Should -Match 'includeArchived:\s*true'
        $client.Requests[0].query | Should -Not -Match '\bmutation\b'
        $client.Requests[1].variables.after | Should -BeExactly 'next'
    }
    It 'returns null membership only after a complete lookup' {
        $items.nodes = @()
        $found = Get-VerifiedIssueProject @arguments
        $found.Item | Should -BeNullOrEmpty
        $found.Project.number | Should -Be 7
    }
    It 'rejects <_> without classifying an identity or completeness failure as access loss' -ForEach @(
        'owner','project-id','number','url','repository','issue-id','issue-number','foreign-7','repeated-item',
        'missing-item-id','missing-archive-state','redacted','missing-content','content-repo','content-id','content-number',
        'fields','views','values','missing-page-info','missing-cursor','item-number','duplicate-field',
        'unknown-option','duplicate-option','duplicate-value','missing-field-id','invalid-view'
    ) {
        switch ($_) {
            'owner' { $page.user.login='Other' }
            'project-id' { $board.id='foreign' }
            'number' { $board.number=8 }
            'url' { $board.url='https://github.com/users/Other/projects/7' }
            'repository' { $page.repository.nameWithOwner='Other/Swypetris' }
            'issue-id' { $page.repository.issue.id='other' }
            'issue-number' { $page.repository.issue.number=1 }
            'foreign-7' { $item.project.id='foreign' }
            'repeated-item' { $items.nodes += $item }
            'missing-item-id' { $item.id=$null }
            'missing-archive-state' { $item.isArchived=$null }
            'redacted' { $item.type='REDACTED' }
            'missing-content' { $item.content=$null }
            'content-repo' { $item.content.repository.nameWithOwner='Other/Swypetris' }
            'content-id' { $item.content.id='other' }
            'content-number' { $item.content.number=1 }
            'fields' { $board.fields.pageInfo.hasNextPage=$true }
            'views' { $board.views.pageInfo.hasNextPage=$true }
            'values' { $item.fieldValues.pageInfo.hasNextPage=$true }
            'missing-page-info' { $items.pageInfo=$null }
            'missing-cursor' { $items.pageInfo.hasNextPage=$true }
            'item-number' { $item.project.number=6 }
            'duplicate-field' { $board.fields.nodes += $board.fields.nodes[1] }
            'unknown-option' { $item.fieldValues.nodes[1].optionId='removed' }
            'duplicate-option' { $board.fields.nodes[1].options += $board.fields.nodes[1].options[0] }
            'duplicate-value' { $item.fieldValues.nodes += $item.fieldValues.nodes[1] }
            'missing-field-id' { $item.fieldValues.nodes[1].field.id=$null }
            'invalid-view' { $board.views.nodes[0].number=$null }
        }
        { Get-VerifiedIssueProject @arguments } | Should -Throw
        $client.ProjectAccessError | Should -BeNullOrEmpty
    }
    It 'checks later pages for duplicate memberships even after finding a match' {
        $items.pageInfo=@{hasNextPage=$true;endCursor='second'}
        $second = New-ReaderPage
        $second.repository.issue.projectItems.nodes[0].id='otherMembership'
        $client.Pages += $second
        { Get-VerifiedIssueProject @arguments } | Should -Throw '*duplicate*'
        $client.Requests.Count | Should -Be 2
    }
    It 'rejects a cursor cycle before requesting an already read page' {
        $client.Pages = @(foreach ($cursor in @('A','B','A')) {
            $next = New-ReaderPage
            $next.repository.issue.projectItems.nodes = @()
            $next.repository.issue.projectItems.pageInfo = @{hasNextPage=$true;endCursor=$cursor}
            $next
        })
        { Get-VerifiedIssueProject @arguments } | Should -Throw '*cursor*'
        $client.Requests.Count | Should -Be 3
    }
    It 'stops further Project reads on the same client after <_>' -ForEach @('INSUFFICIENT_SCOPES','FORBIDDEN','missing-project') {
        if ($_ -eq 'missing-project') { $page.user.projectV2=$null }
        else { $client.Pages=@($_) }
        { Get-VerifiedIssueProject @arguments } | Should -Throw 'ProjectAccessError:*'
        { Get-VerifiedIssueProject @arguments } | Should -Throw 'ProjectAccessError:*'
        $client.Requests.Count | Should -Be 1
    }
    It 'keeps <_> distinct from denied access' -ForEach @('connection reset','Forbidden due to rate limit') {
        $client.Pages=@($_,$page)
        { Get-VerifiedIssueProject @arguments } | Should -Throw $_
        (Get-VerifiedIssueProject @arguments).Item.id | Should -BeExactly 'membership'
        $client.Requests.Count | Should -Be 2
    }
}
