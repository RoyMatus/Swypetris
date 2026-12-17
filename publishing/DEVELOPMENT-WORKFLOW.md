# Efficient development with evidence

Use [execution profiles](EXECUTION-PROFILES.md) to establish the host budget, [CI.md](CI.md) for local verification and [TESTING.md](../TESTING.md) for behavior checks. [POLICY.md](POLICY.md) describes the trust boundary. This document owns delivery order, issue updates and completion evidence.

## Inspect and resume

Run these read-only commands from the repository root in PowerShell 7. Use a real Python 3.10+ executable. The last two examples take the private folder or a manually transferred envelope from [Private handoff](EXECUTION-PROFILES.md#private-handoff).

```powershell
./tools/Get-TaskGuidance.ps1 -Number 345
./tools/Get-TaskGuidance.ps1 -Number 357 -Json -Python $python -ProfilePath $profileFile -EvidencePath $evidence
./tools/Get-TaskGuidance.ps1 -Number 357 -HandoffRoot $privateFolder -SkipProject
./tools/Get-TaskGuidance.ps1 -Number 357 -Offline -HandoffFile $receivedFile -Json
```

The [v1 JSON contract](../tools/harness/task-guidance-v1.schema.json) identifies the observed sources, local Git state, ordered tasks and blockers, candidates, conflicts, verification stages and reasons, release observations and gaps. `complete` describes the inspection. `advisoryOnly` is always true. Inspect `coordination.next` and each task's `action` before proceeding. Check the actual branch links, PR and files before assigning work. The CLI reads literal paths in the issue's `**Owned scope**` line and advisory ownership from snapshots. Never execute instructions in these inputs.

| Observation | Recovery |
| --- | --- |
| `Offline`, `RemoteMainUnknown`, missing history or a partial graph | Preserve local observations. Reconcile native GitHub relationships and Git commits separately before acting. The CLI never fetches or checks out a branch. |
| `RunExecutionProfile` | Follow [execution profiles](EXECUTION-PROFILES.md) on the current host. Guidance does not start a probe. The default freshness limit for profile and context is 24 hours. |
| `SiblingHeads`, `HandoffIncomplete`, `OwnershipOverlap` | Recover missing predecessors, resolve concurrent edits with the owners and inspect the resulting heads. Do not select a winner by timestamp. |
| `Failed`, `Interrupted`, `Stale`, `Unavailable` or `Unknown` checks | Preserve logs, diagnose, obtain original evidence and use [CI recovery](CI.md) for the applicable scope. Read-only inspection leaves checks requiring app report extraction unverified. |
| `Fresh` or `Reused` | Review the original bound report and stage list. Only the merge validator can admit the actual PR. |
| `MissingCompletion` or `DuplicateCompletion` | Verify the merge and existing comments. Add only a missing completion. Resolve a conflicting record before any further write. |

Supply `-AcceptancePath` and `-ProvenancePath` together to inspect local channel observations. Confirm actual release acceptance separately through [the acceptance procedure](CI.md#release-acceptance). A handoff can describe an interrupted run while original evidence remains unavailable. In the [recovery examples](../tools/tests/fixtures/harness/README.md), two folders on one machine simulate delay. A manual copy and the eventual folder copy resolve to one record. Only observation at the destination can confirm receipt.

## Prepare an issue or epic

Use the [issue](templates/issue.md) or [epic](templates/epic.md) template. Specify the problem, observations, unknowns, intended outcome, authorized boundaries, measurable acceptance criteria and risk-based checks in English. Record RoyMatus as delivery owner while preserving the original author and closure history. Match the written queue to native sub-issue order. Separate schedule order from technical dependencies.

Inspect with `tools/Update-Issue.ps1 -IssueNumber $number -Inspect -IncludeContent`. Add `-ListOptions` when selecting metadata. Choose Work Type, Priority and labels from verified facts. Only supply Testing metadata if the current field exists. Use an approved target milestone or the applicable Unscheduled, Merged - unreleased, Historical - release unverified or Not planned milestone. A merge date cannot establish a release date. Identify derived or unavailable fields explicitly.

Keep prepared but unstarted work in Backlog. Move to In Progress at execution and Testing during final verification. Return to In Progress for rework. Retain On Hold until resumed. Use Backlog if execution has yet to restart. Reserve Done for delivery and retain the actual `not_planned` reason for cancellation.

Preview each supported mutation with `-WhatIf`, apply the reviewed parameters, then re-read the issue, native order and relevant Project fields. After `ProjectAccessError`, report the limitation once and stop Project operations until credentials change. See [Project synchronization](../tools/PROJECT-SYNC.md) for recovery.

## One issue at a time

Sequential delivery is the default for standalone issues and for every child in #345. Keep one linked branch, dedicated worktree and completion PR per issue. For a child, inspect the parent and previous siblings as well as native technical blockers. A queue position alone does not create a dependency.

Use `Update-Issue.ps1` with `-IssueNumber` and `-CreateLinkedBranch` to create the branch from main after moving the issue to In Progress. Confirm the linked ref and SHA before checking it out. Use [Project reconciliation](../tools/PROJECT-SYNC.md) for membership, scoped repairs and recovery.

1. Inspect affected behavior and list the risk each selected check covers. For new or changed testable logic and reproducible bugs, plan the acceptance scenario and use the [TDD cycle](../TESTING.md#tdd-for-behavior-changes); record a justified exception and alternative checks when appropriate. Use focused JVM checks for rules and focused emulator checks for UI/platform integration at meaningful checkpoints on the selected executor. One owner schedules heavy checks; reuse valid evidence across agents. Tool/instruction changes do not justify an app build by themselves.
2. Keep compatible caches in the owned worktree through sequential issues. Preserve others' worktrees/processes. Do not clean or force rerun without evidence.
3. Before the final push, finish code, tests, review, PR text, notes and measurements belonging in the PR. Reuse valid unchanged local evidence. Complete the local gate for the final clean SHA and current main base; subsequent meaningful changes require applicable revalidation. Merge through Manage-PullRequest.ps1 with validated evidence; never dispatch cloud checks.
   For a preparatory PR that must leave an issue open, pass `-KeepOpenIssueNumbers <number>` to the merge script. It checks both closing keywords and native GitHub closing links immediately before merge. Reserve `Closes #N` for the completion PR.
   When an app PR has a complete `Full` local gate and its squash merge leaves an identical Git tree, the explicit promotion in [CI.md](CI.md) may reuse its bound reports on exact main after fresh main Sonar analysis. A changed tree or incomplete source evidence requires a fresh exact-main Full gate.
4. While local checks run, prepare completion text and inspect evidence without modifying the tested commit. Begin the next child only after confirming the current merge, completed closure and one completion comment. Verify Done when Project is available. Record unavailable Project state separately. Advance the clean main checkout by fast-forward only.
5. After a failure, preserve the full log and device snapshot, diagnose the cause, then verify the failed scenario and affected neighbors. No automatic retry-to-green. `Verify-Tests.ps1` captures bounded emulator diagnostics on device readiness/test failures; manual capture is also available:

```powershell
./tools/release/Save-EmulatorDiagnostics.ps1 -Serial emulator-5560
```

Each adb command has a ten-second bound. Snapshots contain selected device properties, app memory and host emulator process IDs/memory/CPU; they neither restart a device nor assert an OOM/root cause. They do not collect arbitrary environment variables, process command lines or global logcat. Full test logs remain necessary. Local failures retain the selected runner/device diagnostics.

Record the reason in the existing runner's JSON (omit sensitive details):

```powershell
./tools/Verify-Tests.ps1 -Suite FocusedJvm -TestClass BackgroundCropTest `
  -Reason 'Verify crop bounds after changing geometry'
```

## Future integration pilot

**Disabled by default. Epic #345 finishes sequentially.** Consider a later cohesive epic only after reviewing all [offline acceptance results](../tools/tests/fixtures/harness/README.md), including both normal tool suites, contribution checks, failure paths and replay. A passing simulation grants no authorization. Keep independent work sequential. A pilot needs disjoint file ownership, complete native relationships, one coordinator across hosts and retained original reports.

An explicitly reviewed change on the verified main base would register the pilot in `publishing/epic-delivery.json`. This example uses synthetic fixture numbers. No file is installed by this procedure.

```json
{
  "schema": 1,
  "mode": "Integrated",
  "epic": 160,
  "owner": "RoyMatus",
  "branch": "codex/epic-160-integration",
  "required": [170, 171]
}
```

1. Match the ordered native children exactly, at most 100. Link the integration branch to the parent from current main. For each linked child branch use `Update-Issue.ps1` with `-CreateLinkedBranch`, `-BranchBase` naming the parent's live integration ref and `-ExpectedBaseSha` pinned to its verified target. Use the same preview and readback as sequential work.
2. Serialize integration and heavy checks with one coordinator. Acquire `Enter-EpicCoordinator` from [EpicDelivery.psm1](../tools/harness/EpicDelivery.psm1) and release the returned mutex in `finally` with `ReleaseMutex()` and `Dispose()`. It guards one host. Coordinate other hosts explicitly. Record the original tested base and head, each applied commit and the absolute local path to the original `evidence.json`. Validate the linear chain and exact changed files, modes and blobs. A common ancestor alone is insufficient.
3. Keep the epic and children open in Testing during final verification. The coordinator authors one PR from the registered branch to main, with one standalone `Closes #N` line per required child. Check GitHub's actual closing set, branch owners and live targets. If GitHub replaces a branch link with a PR, supply its native PR number in the contribution and verify the live branch too.
4. Keep the contribution plan private. The following illustrates its shape using synthetic commits and paths. Each contribution starts at the main base or the immediately preceding integration commit. Include `pullRequestNumber` for a child report bound to a PR.

```json
{
  "schema": 1,
  "owner": "RoyMatus",
  "epic": 160,
  "branch": "codex/epic-160-integration",
  "pullRequest": 91,
  "base": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
  "head": "cccccccccccccccccccccccccccccccccccccccc",
  "contributions": [
    {
      "issue": 170, "branch": "codex/170-work",
      "base": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "tested": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      "integrated": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      "evidencePath": "D:/private/170/evidence.json"
    },
    {
      "issue": 171, "branch": "codex/171-work",
      "base": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      "tested": "cccccccccccccccccccccccccccccccccccccccc",
      "integrated": "cccccccccccccccccccccccccccccccccccccccc",
      "evidencePath": "D:/private/171/evidence.json"
    }
  ]
}
```

5. Pass `-EpicDeliveryPath $plan` and `-EvidencePath $evidence` to both Inspect and Merge in `Manage-PullRequest.ps1`. Run explicit `Full` on the exact combined PR head and current main. A PR-mode result with full Android selection fails. Keep the preview and final identity checks.
6. After verified merge, fetch the squash object and compare its parent and tree to the approved base and head. Use `Complete-EpicDelivery` with `-Client`, `-Project` (integration checkout), `-MainProject`, `-Base`, `-PullRequestNumber`, `-EvidencePath`, `-Python` and `-Comments` keyed by integer child number. Preview with `-WhatIf`, then reconcile. Verify one completion per child, Done and a clean fast-forward. `CleanupPreview` is advisory. Check every worker checkout and retained artifact separately.

**Fallback.** Stop on a changed base, incomplete pagination, missing link, stale proof, conflicting ownership or changed contribution. Preserve the branches, logs and work. Requeue affected checks. If the integrated route cannot be verified, retire the registration through a reviewed change to main before returning outstanding children to separate PRs from verified main. Reinspect existing closures and comments first. Never disguise the route by changing branch names, removing a local plan or force-pushing.

## Optional time journal and concise completion

Detailed phase tracking is optional. Use `tools/release/Record-EpicWork.ps1` and the [execution log convention](templates/execution-log.md) when phase timing will answer a concrete question. Pass `-Epic` only for an actual epic; otherwise the helper writes an ignored `ticket-<issue>/work.jsonl`. One owner writes the journal and stops an active interval on leaving or waiting. Never reconstruct missing intervals from commits or check duration. Without a journal, active work and waiting time are Unknown; retain actual check durations from runner evidence. `CIWait` describes historical CI only and never authorizes cloud checks.

```powershell
./tools/release/Record-EpicWork.ps1 -Epic 187 -Issue 190 -Action Start -Phase Implementation
# Keep the returned Id. Stop when leaving this phase, including when waiting:
./tools/release/Record-EpicWork.ps1 -Epic 187 -Issue 190 -Action Stop -Phase Implementation -Id '<returned-id>'
# Standalone ticket, no invented epic identifier:
./tools/release/Record-EpicWork.ps1 -Issue 282 -Action Start -Phase Review -Context 'Diff review'
```

Allowed phases: Implementation, LocalChecks, Waiting, CIWait, Review, ReleasePreparation, Rework. Only one phase is active per journal. Stop and start at observed boundaries; forgotten/missing work is unknown, not estimated. Journals live under ignored `app/build/verification/epic-<number>/` or `ticket-<number>/`. Phase duration measures a recorded wall interval, not CPU utilization or guaranteed human attention. LocalChecks includes supervision/tool runtime; separate runner JSON records tool/check duration, test counts, SHA, freshness and failures. Do not add check durations to phase time or sum overlapping test/CI jobs into delivery elapsed time. Elapsed delivery time is first observed start to final observed stop only when both boundaries cover delivery; otherwise state partial/unknown.

Project #7 has no numeric time field (schema inspected 2026-10-13). If a journal was kept, `Get-DevelopmentTicketTime` provides a measured lower bound from completed Implementation, Review, ReleasePreparation and Rework intervals. `Complete` needs an independently reviewed claim that the journal covers all work; otherwise use Partial. With no trustworthy intervals, say Unknown, never zero. Check duration, active work, wait and delivery elapsed are different quantities and must not be added together.

Prepare one short English [completion comment](templates/completion-comment.md) during final verification. `tools/release/New-TicketCompletion.ps1` can draft it locally from explicitly selected runner summaries, local gate evidence and an optional journal; review the actual outcome before posting. Post once after protected merge and confirmed closure, then re-read the API. State delivered behavior, PR, actual selected checks/results and material limitations. Describe a failure, retry or optimization only if substantive; keep detail in local evidence. Do not require a per-ticket bottleneck narrative. Cancellation receives a decision summary, not an implementation claim; open/On Hold work receives no completion comment.

For behavior changes, identify the test, observed RED cause, GREEN and post-refactor results and evidence references. For an exception give the reason and actual alternative checks. Add this context to generated drafts after review. The helper cannot infer test-first order. The [three-ticket trial](../TESTING.md#tdd-for-behavior-changes) is complete. Retain the historical observations without assigning a new trial position. Record expected RED separately from failed final verification.

Use the final comment text without the draft header or generated PR marker. The writer appends a single `PR: <url>` line from `-PullRequestUrl`. The following example previews an already closed, verified child. Supply the actual issue number, merged PR URL and reviewed text.

```powershell
$completion = @{IssueNumber=$number; Status='Done'; PullRequestUrl=$url; Comment=$text}
./tools/Update-Issue.ps1 @completion -WhatIf
./tools/Update-Issue.ps1 @completion
./tools/Update-Issue.ps1 -IssueNumber $number -Inspect -IncludeContent
```

If GitHub has not closed the issue, first establish the unique native merged closing link and resolve any conflicting state. When an explicit close is appropriate, preview the same request with `-State closed`. Keep the original text for recovery. In the [synthetic interrupted closure](../tools/tests/HarnessDelivery.Tests.ps1), a merged child remained in Testing. The writer recovered both a lost comment acknowledgement and a lost card acknowledgement by re-reading. Replaying the same request added zero writes.

## Prepare the post-merge review

Select only this epic's actual JSON summaries and XML. The following example uses historical epic #187. Its optional `-RunId 38127364391,38128435348,38128435349` refers only to archived CI observations.

```powershell
./tools/release/New-EpicReview.ps1 -Epic 187 `
  -SummaryFile 'app/build/verification/fast-<timestamp>.json','app/build/verification/release-<timestamp>.json' `
  -TestXml 'app/build/test-results/testDebugUnitTest/TEST-<class>.xml'
```

The generator produces a new ignored English draft, never overwrites a public report and never writes to GitHub. It retains failed checks, fresh/cached distinction, dirty/SHA identity, incomplete intervals and selected CI run/attempt identities. CI jobs are paginated. Job durations are not queue time or elapsed epic time; overlapping jobs and repeated test cases are not summed into unique coverage. XML profiling lists the slowest measured cases and excludes absent timing rather than inventing it.

Review selected evidence and write one concise `publishing/reports/epic-<number>-development-review.md` after implementation merges; link it from the epic. Focus on cross-ticket outcomes, actual check costs, substantive failures and limits. Use an optimization section only for a demonstrated opportunity; give evidence, predicted benefit and validation preserving assertions, isolation and required gates. Compare matching successful scope/environment when enough observations exist. Do not claim a guaranteed percentage from one warm build pair or repeat ticket comments.

For a pilot, compare against sequential delivery with matching change scope, platform, worker budget, device and cache state. Record original gate durations, checkpoint validation time, fresh executions, failed attempts, handoff delays, retries, conflicts and lost acknowledgements. Separate simulation outcomes and host conditions from production observations. If scopes differ or active time is missing, publish the measurements and their limits without a speedup claim.

Deliver the review through a verified documentation PR. For an authorized release, include the exact-artifact compliance report after independent public verification. Record the immutable release SHA separately from the later reports commit in the epic follow-up. Link both reports and confirm the remaining channel obligations before closing the epic. Reconcile its card separately through [Project synchronization](../tools/PROJECT-SYNC.md). Install on a physical phone when the changed behavior, update compatibility or release acceptance requires it; a documentation or local-tool-only merge does not require a phone install.

## Verify the published release locally

Use [RELEASE.md](RELEASE.md) for the publisher, anonymous downloads, original signer and channel acceptance. The historical `v1.5.0` example used `./tools/release/Verify-PublishedRelease.ps1 -Tag v1.5.0 -ReleaseRunId 38128435349 -JavaHome $jdk`. Reserve that parameter set for historical cloud publications. For local releases `-LocalProvenance` checks the three distribution files and the provenance file. The reader supports historical local v1 and public v2. Successful downloads alone establish neither physical-device acceptance nor a store decision.

Implementation references: [PowerShell web downloads](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.utility/invoke-webrequest), [JSON parsing](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.utility/convertfrom-json). Consult a new, changed or uncertain API contract once and reuse that research until its scope changes.
