# Issue project synchronization

Use the repository's existing authenticated local API client for [RoyMatus/Swypetris](https://github.com/RoyMatus/Swypetris) and [RoyMatus Project 7](https://github.com/users/RoyMatus/projects/7). Check owner, URL and global ID `PVT_kwHOAPYCks4Bk5rX` before any write. Another owner's Project 7 is unrelated. Keep credentials private. Never expand permissions implicitly or dispatch the archived `project-sync.yml` workflow.

## Inspect without changes

```powershell
./tools/Sync-IssueProject.ps1 -Inspect
./tools/Sync-IssueProject.ps1 -Inspect -IssueNumbers 345,357
./tools/Update-Issue.ps1 -IssueNumber 357 -Inspect -IncludeContent -ListOptions
```

The first command compares open repository issues with board membership and view filters. A restrictive view can hide an existing item. The second returns the scoped issue graph including native links, comments, Project fields and availability. Check `Relations.Findings`, `Relations.OutsideScope`, `Complete` and per-row errors. Expand **read** scope when a parent or dependency is missing. An external relationship never expands write authorization. Use the third command to review the available metadata options. Keep `-Inspect` separate from `-WhatIf` and mutations.

After `ProjectAccessError`, report the access limitation once and stop all Project operations until credentials change. Continue independent inspection with `./tools/Get-TaskGuidance.ps1 -Number 357 -SkipProject` or `-Offline`. Mark unavailable fields as unknown. Resolve partial pagination, duplicate items, unexpected identities and changed field definitions before writing.

## Reconcile a named scope

Use this after creation, reopening or an interrupted delivery. Supply only the actual authorized positive issue numbers, each once, in `$numbers`. Check the preview against the intended changes before applying. There is no board-wide write mode.

```powershell
./tools/Sync-IssueProject.ps1 -IssueNumbers $numbers -WhatIf
./tools/Sync-IssueProject.ps1 -IssueNumbers $numbers
./tools/Sync-IssueProject.ps1 -IssueNumbers $numbers -Inspect
```

| Observed state | Permitted repair |
| --- | --- |
| Open, missing or archived | Add or unarchive the card. Supply Backlog for a missing status or stale Done. Preserve active work. |
| Explicit On Hold or cancelled with `not_planned` | Preserve the decision. |
| Closed child or standalone issue | Require completed closure and one native merged closing PR on main in this repository. Repair membership and Done. |
| Closed parent | Inspect the ordered native children and their delivery first. Reconcile this parent by itself with `-ReconcileEpic`. |

For a completed epic, preview `./tools/Sync-IssueProject.ps1 -IssueNumbers $epic -ReconcileEpic -WhatIf`. Verify all child deliveries and the parent's completed closure. Apply the same command without `-WhatIf`, then use `-Inspect -IssueNumbers $epic` to re-read the parent. The children are evidence inputs only. The command does not close issues or post comments.

## Recover after interruption

Review `Actions`, `Confirmed`, `RemainingIssues` and `RemainingStatusIssues` on a scoped repair. Verify each target through the API. Account for intentional holds and cancellations before treating residual entries as defects. The writer validates the whole requested scope before starting and checks each mutation against fresh facts. A timeout may follow a committed write. Preserve confirmed operations, re-read the original targets and preview only the remaining changes. Stop on a changed item, status, native link or conflicting comment.

For issue metadata, linked branches, explicit status transitions and completion comments use [the delivery workflow](../publishing/DEVELOPMENT-WORKFLOW.md). `Update-Issue.ps1` supports additive `-AddLabels` and `-AddAssignees`, plus `-ParentIssueNumber`, `-BlockedByIssueNumbers` and `-BlocksIssueNumbers` for actual relationships. Recheck both ends and native order after changes. Reuse identical completion text and the verified `-PullRequestUrl` when reconciling a lost response. In the [synthetic closed-in-Testing case](tests/HarnessDelivery.Tests.ps1), one comment and one status change completed the delivery. Replay issued no further writes.

Offline fixtures include [membership and status checks](tests/Sync-IssueProject.Checks.ps1) and the [recovery contract](tests/fixtures/harness/README.md). Their synthetic issue numbers never identify repair targets.
