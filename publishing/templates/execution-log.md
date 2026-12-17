# Optional ticket execution journal

Use [Record-EpicWork.ps1](../../tools/release/Record-EpicWork.ps1) only when measured phase timing answers a concrete question. The ignored `app/build/verification/epic-E/work.jsonl` or `ticket-N/work.jsonl` holds UTC Start and Stop events. One owner records boundaries. Stop an active interval before leaving or waiting. Never reconstruct missing time from commits or include private data.

| Observation | Evidence to retain |
| --- | --- |
| Phase | Issue, returned interval ID, phase, actual start and stop, coverage gap |
| Verification | Head, base, mode, check, scope, result, counts, duration and original report |
| Recovery | Failure, diagnosis, rework, retry, original stage time and separate reuse validation time |
| Comparison | Host profile, budget, device class, cache and toolchain conditions, comparable scope or explicit limits |

`Get-DevelopmentTicketTime` counts completed Implementation, Review, ReleasePreparation and Rework intervals as a lower bound. Claim Complete only after independent coverage review. Missing coverage remains Partial or Unknown. Keep runner durations, waiting, recorded active work and elapsed delivery separate. Never add overlapping jobs. See the [journal procedure](../DEVELOPMENT-WORKFLOW.md#optional-time-journal-and-concise-completion).
