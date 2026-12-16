BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../harness/IssueRelations.psm1') -Force
}

Describe 'Test-IssueRelations' {
    It 'accepts empty input and a single issue without relations' {
        $empty = Test-IssueRelations -Issues @()
        $empty.Complete | Should -BeTrue
        @($empty.Findings).Count | Should -Be 0
        @($empty.OutsideScope).Count | Should -Be 0

        $single = Test-IssueRelations -Issues @(@{ Number=7; ParentIssue=$null; Children=@(); BlockedBy=@(); Blocking=@(); State='open'; StateReason=$null })
        $single.Complete | Should -BeTrue
        @($single.Findings).Count | Should -Be 0
    }

    It 'reports out-of-scope references as unverified, not as proven relation errors' {
        $issue = @{ Number=7; ParentIssue=90; Children=@(); BlockedBy=@(91); Blocking=@(); State='open'; StateReason=$null }
        $result = Test-IssueRelations -Issues @($issue)
        $result.Complete | Should -BeFalse
        @($result.Findings).Count | Should -Be 0
        @($result.OutsideScope) | Should -Be @(90,91)
    }

    It 'handles more than 101 nodes and multiple independent parent trees without inferred links' {
        $issues = [Collections.Generic.List[object]]::new()
        foreach ($root in 1,11,21,31,41,51,61,71,81,91,101,111,121,131) {
            $children = [int[]]@(($root + 1)..($root + 9))
            $issues.Add(@{ Number=$root; ParentIssue=$null; Children=$children; BlockedBy=@(); Blocking=@(); State='open'; StateReason=$null })
            foreach ($child in $children) {
                $issues.Add(@{ Number=$child; ParentIssue=$root; Children=@(); BlockedBy=@(); Blocking=@(); State='open'; StateReason=$null })
            }
        }
        $issues.Count | Should -Be 140
        $result = Test-IssueRelations -Issues $issues.ToArray()
        $result.Complete | Should -BeTrue
        @($result.Findings).Count | Should -Be 0
        @($result.OutsideScope).Count | Should -Be 0
    }

    It 'detects duplicate nodes, duplicate relation entries, and self-links' {
        $issues = @(
            @{ Number=1; ParentIssue=1; Children=@(1,1); BlockedBy=@(1); Blocking=@(); State='open'; StateReason=$null },
            @{ Number=1; ParentIssue=$null; Children=@(); BlockedBy=@(); Blocking=@(); State='closed'; StateReason='completed' }
        )
        $result = Test-IssueRelations -Issues $issues
        $result.Complete | Should -BeFalse
        $codes = @($result.Findings.Code)
        $codes | Should -Contain 'DUPLICATE_ISSUE'
        $codes | Should -Contain 'DUPLICATE_RELATION'
        $codes | Should -Contain 'SELF_LINK'
    }

    It 'checks parent-child reciprocity and detects parent-child cycles' {
        $issues = @(
            @{ Number=1; ParentIssue=3; Children=@(2); BlockedBy=@(); Blocking=@(); State='open'; StateReason=$null },
            @{ Number=2; ParentIssue=9; Children=@(); BlockedBy=@(); Blocking=@(); State='open'; StateReason=$null },
            @{ Number=3; ParentIssue=1; Children=@(); BlockedBy=@(); Blocking=@(); State='closed'; StateReason='not_planned' }
        )
        $result = Test-IssueRelations -Issues $issues
        $result.Complete | Should -BeFalse
        $codes = @($result.Findings.Code)
        $codes | Should -Contain 'PARENT_CHILD_MISSING_CHILD'
        $codes | Should -Contain 'CHILD_MISSING_PARENT'
        $codes | Should -Contain 'PARENT_CHILD_CYCLE'
        @($result.OutsideScope) | Should -Be @(9)
    }

    It 'checks dependency reciprocity and detects dependency cycles separately' {
        $issues = @(
            @{ Number=10; ParentIssue=$null; Children=@(); BlockedBy=@(11); Blocking=@(); State='open'; StateReason=$null },
            @{ Number=11; ParentIssue=$null; Children=@(); BlockedBy=@(12); Blocking=@(10,12); State='open'; StateReason=$null },
            @{ Number=12; ParentIssue=$null; Children=@(); BlockedBy=@(11); Blocking=@(11); State='open'; StateReason=$null },
            @{ Number=13; ParentIssue=$null; Children=@(); BlockedBy=@(99); Blocking=@(); State='open'; StateReason=$null },
            @{ Number=14; ParentIssue=$null; Children=@(); BlockedBy=@(15); Blocking=@(); State='open'; StateReason=$null },
            @{ Number=15; ParentIssue=$null; Children=@(); BlockedBy=@(); Blocking=@(); State='open'; StateReason=$null }
        )
        $result = Test-IssueRelations -Issues $issues
        $result.Complete | Should -BeFalse
        @($result.Findings.Code) | Should -Contain 'DEPENDENCY_CYCLE'
        @($result.Findings.Code) | Should -Contain 'DEPENDENCY_MISSING_BLOCKING'
        @($result.OutsideScope) | Should -Be @(99)
        @($result.Findings | Where-Object RelatedNumber -eq 99).Count | Should -Be 0
    }

    It 'flags a later child blocking an earlier child without inventing order dependencies' {
        $independent = @(
            @{ Number=1; ParentIssue=$null; Children=@(2,3); BlockedBy=@(); Blocking=@(); State='open'; StateReason=$null },
            @{ Number=2; ParentIssue=1; Children=@(); BlockedBy=@(); Blocking=@(); State='open'; StateReason=$null },
            @{ Number=3; ParentIssue=1; Children=@(); BlockedBy=@(); Blocking=@(); State='open'; StateReason=$null }
        )
        (Test-IssueRelations -Issues $independent).Complete | Should -BeTrue

        $independent[1].BlockedBy = @(3)
        $independent[2].Blocking = @(2)
        $result = Test-IssueRelations -Issues $independent
        $result.Complete | Should -BeFalse
        @($result.Findings.Code) | Should -Contain 'CHILD_ORDER_CONTRADICTS_DEPENDENCY'
    }

    It 'does not mutate the supplied issue graph' {
        $issues = @(
            @{ Number=1; ParentIssue=$null; Children=@(2); BlockedBy=@(); Blocking=@(); State='open'; StateReason=$null },
            @{ Number=2; ParentIssue=1; Children=@(); BlockedBy=@(); Blocking=@(); State='open'; StateReason=$null }
        )
        $before = ConvertTo-Json -InputObject $issues -Depth 8 -Compress
        $null = Test-IssueRelations -Issues $issues
        $after = ConvertTo-Json -InputObject $issues -Depth 8 -Compress
        $after | Should -BeExactly $before
    }
}
