# Recovery contract review

Reviewed for issue 358 on Windows against the public commands on main at `b84a33a`. The inputs below are synthetic. No external checkout, GitHub service, publication, device or private storage provider is required.

| Portable behavior | Swypetris fixture | Independent expectation |
| --- | --- | --- |
| Missing original evidence | [Interrupted record](standalone-v1.json) and [command runner](../../HarnessWorkflow.Tests.ps1) | Preserve the interruption and report unavailable commits. A summary cannot prove success or authorize publication. |
| Delayed copy or manual transfer | [Offline graph](OfflineGraph.psm1) and the command runner | The writer sees one file and no remote acknowledgement. The reader sees zero records, then one, even when both inputs arrive. An incomplete chain or a sibling conflict suppresses suggestions. |
| One writer per scope | Two workers claim the same file | No candidate until ownership is resolved. No network writes or index changes during inspection. |
| Interrupted delivery | [Delivery service](DeliveryGitHub.psm1) and [replay tests](../../HarnessDelivery.Tests.ps1) | Standalone and sequential delivery each require one merge, one comment and one card change. Two integrated children require one merge, two comments, two card changes and one fast-forward. Replaying a lost response adds zero writes. |
| Stale or incomplete approval | Late base, partial pagination or PR-mode proof for integrated delivery | Zero writes and zero local advances. |
| Bound original checks | [Python command tests](../../../ci/test_harness_workflow.py) | Independent stage lists. A changed checkpoint fails before copying. The synthetic Python result can be restored once. Sonar, install, launch and device stages cannot be replayed. |

The reusable parts are the expected transitions, stable snapshot identity and refusal cases. Repository names, Project identity, issue links, stage inventories, signing and store decisions belong to the receiving project. Re-evaluate those inputs before adapting the examples. The earlier audit's shared file count does not establish policy compatibility.

The two directories and local clone simulate transport on one machine. The 2.5 seconds in the recovery fixture belong to an invented report. Measured suite durations are recorded separately in the issue and epic review.
