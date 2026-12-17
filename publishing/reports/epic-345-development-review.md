# Epic 345 development review

[Delivery and recovery](https://github.com/RoyMatus/Swypetris/issues/345) · [Project 7](https://github.com/users/RoyMatus/projects/7) · 16–17 December 2026

All 14 children reached main in their original order, from `bb2403f` through `203c804`. The API confirmed one completed closure, a merged completion PR, one evidence comment and a Done card per child. The table links directly to the observations and changes. The additional fixture repair in #373 left the original closing reference intact. The sequential workflow remains the default.

## What changed

- **#346–349** made Git selection deterministic on Windows, isolated tool fixtures, and gave the planner, runner and validator a common stage order. Against 1,659 original paths and two additions, no Full route narrowed. Three helpers and four supplemental classes stopped appearing as ordinary filters. All 67 ordinary class filters resolved. Unknown inputs and mixed app and isolated harness changes still require explicit Full. Only four successful stages are eligible for checkpoint recovery. Original hashes and live quality outputs must match.
- **#350–351** checked the repository, Project owner and global ID, paginated relationships, native order and status before scoped writes. Adversarial fixtures exercised stalled cursors, a foreign board, interrupted writes, held tasks, 64-bit IDs and replays. A live preview of an already completed #350 required no new write. The API offers no transaction across issue and board operations.
- **#352–354** introduced advisory worker and coordinator summaries, private immutable envelopes and an optional future combined PR. Tests caught unsafe serialization and conflicting records. A reviewed base policy, verified contribution chain, current refs, original evidence and Full are required for combined delivery. Ancestry alone accepted 27 unsafe synthetic cases. The live branch association can move to the PR, so both forms need verification.
- **#355–356** separated the allowlisted public release record from the private signed snapshot. Tests reproduced excessive disclosure and premature acceptance. Physical updates, activated scenarios, reviewed notes and each channel's history have separate evidence. Negative controls rejected skips, ambiguous uploads, a debug manifest and status-only claims.
- **#357–359** added read-only advice, workflow fixtures and revised guidance. A live read of #345 returned the ordered 14 delivered children. With no original gate or host report supplied it still requested those inputs. Offline #359 marked remote state unknown. The Git index and head stayed unchanged. Documentation review covered 17 files, 118 internal links and anchors, 77 flag uses, 17 PowerShell blocks and two JSON samples. The advisory example was previewed. No Android execution was needed for prose.

## Verification ledger

Seconds from local Windows logs. Each tool cell gives passed cases / stage seconds. Pester had two permitted platform skips per listed run. Each Full entry includes lint, detekt, 185 previously computed JVM results, JaCoCo, a successful Sonar Quality Gate, APK installation, launcher smoke and 243 passing API 35 cases. The five opt-in skips per regression represent four release obligations and one unrequested energy measurement. Dash means outside scope. Counts across rows overlap.

| Evidence | PR | Head → squash | Scope | Wall s | Python | Pester | Quality s | Sonar s | Android s |
| --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [#346](https://github.com/RoyMatus/Swypetris/issues/346#issuecomment-7770607604) | [#360](https://github.com/RoyMatus/Swypetris/pull/360) | `8b1ab80` → `d612a3a` | Full | 1116.13 | 133 / 31.00 | 185 / 56.61 | 46.03 | 77.21 | 887.54 |
| [#347](https://github.com/RoyMatus/Swypetris/issues/347#issuecomment-7771374318) | [#361](https://github.com/RoyMatus/Swypetris/pull/361) | `ea9b58d` → `28b2858` | Full | 1168.54 | 145 / 37.28 | 185 / 56.32 | 34.68 | 87.51 | 929.29 |
| [#348](https://github.com/RoyMatus/Swypetris/issues/348#issuecomment-7773625536) | [#362](https://github.com/RoyMatus/Swypetris/pull/362) | `ceb32d2` → `46012e5` | Full² | 1285.58 | 149 / 45.04 | 193 / 96.85 | 71.90 | 130.19 | 1125.07 |
| [#349](https://github.com/RoyMatus/Swypetris/issues/349#issuecomment-7777015930) | [#363](https://github.com/RoyMatus/Swypetris/pull/363) | `53dd8de` → `ba28884` | Full | 1440.23 | 158 / 55.54 | 201 / 71.29 | 71.16 | 100.14 | 1117.99 |
| [#350](https://github.com/RoyMatus/Swypetris/issues/350#issuecomment-7778194418) | [#364](https://github.com/RoyMatus/Swypetris/pull/364) | `eb0e31f` → `17e30b5` | Full | 1537.69 | 158 / 51.21 | 257 / 67.10 | 52.21 | 106.90 | 1231.07 |
| [#351](https://github.com/RoyMatus/Swypetris/issues/351#issuecomment-7779283002) | [#365](https://github.com/RoyMatus/Swypetris/pull/365) | `fc7013f` → `cfd2c91` | Full | 1510.92 | 158 / 48.35 | 308 / 67.60 | 33.71 | 109.11 | 1223.58 |
| [#352](https://github.com/RoyMatus/Swypetris/issues/352#issuecomment-7780323791) | [#366](https://github.com/RoyMatus/Swypetris/pull/366) | `1dcae72` → `772026a` | Full | 1612.94 | 160 / 53.23 | 342 / 74.76 | 41.68 | 88.09 | 1325.49 |
| [#353](https://github.com/RoyMatus/Swypetris/issues/353#issuecomment-7780703129) | [#367](https://github.com/RoyMatus/Swypetris/pull/367) | `982a78c` → `806fa9b` | Tools | 134.82 | 160 / 54.82 | 371 / 77.78 | — | — | — |
| [#354](https://github.com/RoyMatus/Swypetris/issues/354#issuecomment-7797918362) | [#368](https://github.com/RoyMatus/Swypetris/pull/368) | `aa1f81c` → `29f9721` | Full | 1324.67 | 160 / 63.86 | 444 / 113.06 | 82.65 | 102.18 | 928.49 |
| [#355](https://github.com/RoyMatus/Swypetris/issues/355#issuecomment-7798118752) | [#369](https://github.com/RoyMatus/Swypetris/pull/369) | `70c329e` → `4d18b10` | Tools | 155.53 | 160 / 49.12 | 478 / 104.73 | — | — | — |
| [#356](https://github.com/RoyMatus/Swypetris/issues/356#issuecomment-7798352960) | [#370](https://github.com/RoyMatus/Swypetris/pull/370) | `1ae4bcc` → `32514d7` | Tools | 136.44 | 160 / 36.80 | 527 / 98.22 | — | — | — |
| [#357](https://github.com/RoyMatus/Swypetris/issues/357#issuecomment-7798742268) | [#371](https://github.com/RoyMatus/Swypetris/pull/371) | `9f2874b` → `b84a33a` | Tools | 142.30 | 160 / 41.08 | 552 / 99.81 | — | — | — |
| [#358](https://github.com/RoyMatus/Swypetris/issues/358#issuecomment-7799233002) | [#372](https://github.com/RoyMatus/Swypetris/pull/372) | `64bff53` → `fd97f91` | Tools¹ | 177.75 | 163 / 65.23 | 564 / 110.04 | — | — | — |
| [#358](https://github.com/RoyMatus/Swypetris/issues/358#issuecomment-7799233002) | [#373](https://github.com/RoyMatus/Swypetris/pull/373) | `33df563` → `47d336e` | Tools | 152.96 | 163 / 48.43 | 564 / 101.79 | — | — | — |
| [#359](https://github.com/RoyMatus/Swypetris/issues/359#issuecomment-7799457435) | [#374](https://github.com/RoyMatus/Swypetris/pull/374) | `0f26cb4` → `203c804` | Docs | 1.90 | — | — | — | — | — |

¹ The first #358 gate returned success despite a Pester container teardown failure on read-only Git objects. We retained that log and corrected the fixture in #373. The repeat passed, including a separate log and residue inspection. Assertion totals alone cannot rule out infrastructure errors.

² #348 resumed after diagnosis. The displayed Python, Pester and quality durations belong to the original run. Quality report validation also came from the original run (0.29 s). They do not add to the resumed wall time. Analysis, installation, launch and Android tests ran again. No other child reused complete stage snapshots. JVM cache hits are a separate measurement.

## Failures and recovery

| Scope | Observation and action |
| --- | --- |
| #346 | Two Git installations, inherited empty values and cross-module mocks broke startup or order independence. Reverse and isolated runs confirmed repairs. A transient staging rename failure did not recur. A separate Gradle home avoided a damaged shared transform. Two premature menu clicks led to intro synchronization and 17 passing focused cases in 59.007 s. |
| #347–348 | Fifteen routing cases exposed gaps. Negative checks then covered missing, duplicate and reordered results. A Compose capture timeout and later offline emulator stopped the first #348 run at 1,442.59 s. Both affected classes passed 14 cases in 202.23 s. The underlying device interruption remains unexplained. |
| #349 | Runs of 1,587.35 and 1,550.08 s exposed intro and wake coordination failures. The tests now wait for actual frames and display transitions. Focused groups passed 29 cases in 297.93 s and 17 in 92.60 s before fresh Full. Four earlier snapshots were checked read-only. |
| #350–354 | Corrected an unintended closing reference before merge. Write fixtures exercised lost acknowledgements and preview scope. Handoff tests exposed name, digest and encoding errors. The first #354 run stopped at 158.38 s with 11 Pester isolation failures. Scoped cleanup restored order independence. The link correction passed 123 related checks. |
| #355–359 | Focused release checks passed 56 and 79 cases respectively. The #357 tool run stopped at 140.97 s with 37 ambiguous mocks. Isolation restored 62 passing cases in both orders. See #358 teardown above. The first link scan treated a template placeholder as a path. Concrete links passed after excluding placeholder syntax. |

## Cost and transfer limits

Eight child PRs required Full. Android took 887.54–1,325.49 s per successful Full run, the largest measured stage. After eight isolated paths received explicit routing with negative controls in #352, six tool-only PRs (including the repair) ran without Gradle, Sonar or a device. Five clean tool runs took 134.82–155.53 s. The documentation gate took 1.90 s. These are different workloads. There is no paired estimate of elapsed time saved. Preparation, queueing, individual checkpoint validation overhead and unrecorded active time remain unknown.

[Offline scenarios](../../tools/tests/fixtures/harness/README.md) covered standalone, sequential and integrated routes, restricted access, dependency errors, stale inputs, missing history, corrupt snapshots, concurrent ownership, lost acknowledgements and retry safety. Two isolated local folders reproduced manual transfer and delayed synchronization. They cannot establish receipt on a second computer. No live combined epic was attempted. Retain one coordinator and sequential delivery until a separately reviewed pilot meets the [adoption criteria](../DEVELOPMENT-WORKFLOW.md#future-integration-pilot). Reconcile original evidence before switching routes.

The audit baseline and final implementation have identical production source. Only instrumentation synchronization changed under the app module. No energy measurement, product redesign or deferred gameplay work was undertaken.

## Separate release work

The owner separately authorized [stable distribution](https://github.com/RoyMatus/Swypetris/releases/tag/v1.11.6) after the child merges. [PR #375](https://github.com/RoyMatus/Swypetris/pull/375) advances version metadata to 1.11.6 (39), distinguishes both channel baselines and corrects one instrumentation timing race. No game code changed. The host had eight logical processors. An initial wait for another project's emulator to exit delayed the run by about 30 minutes. We then checked actual competition and limited Swypetris to one isolated emulator and two Gradle workers for the PR.

- The original head `5b3aa40` stopped after 745.85 s before installation because Android System UI had hung during boot. A second boot showed the same fault before another gate started. The next boot used four emulator cores and 4 GiB after several low-load readings. No individual cause for the system failure was established.
- The resumed attempt took 2,210.96 s. Validating four reused stages took 23.58 s. Sonar passed again in 342.64 s. The Android stage took 1,769.83 s with 242 passing, five skipped and one failure. Device input logs showed the host read at 12:35:48.979 preceded actual popup focus at 12:35:49.025 by 46 ms. The failure occurred with playback active.
- The test now waits for host and native popup focus before asserting the original behavior. All eight focused tests passed in 103.477 s including all three dismissal paths. The original XML, input events, logcat and diagnostics are retained. GitHub briefly reported the previous PR head after the push. Readback confirmed the new branch and PR SHA without another push.
- Fresh Full verification for `66e5c13` passed in 1,520.31 s. Python passed 163 cases (63.42 s), Pester passed 564 with two allowed skips (139.18 s), quality took 80.61 s with the same 185 up-to-date JVM results, Sonar passed in 112.01 s and Android passed 243 cases with five opt-in skips (1,100.86 s). All three focus transfers were present in the device log.
- The release commit is [`8871062457fb10e5dcf514d318c06d62d036abe5`](https://github.com/RoyMatus/Swypetris/commit/8871062457fb10e5dcf514d318c06d62d036abe5). Its tree `592cb943470cac8aadea20143bd6c25b688581b0` matches the PR. The later documentation merge has its own identity in the [epic closure](https://github.com/RoyMatus/Swypetris/issues/345). The [release review](release-v1.11.6-compliance.md) covers the exact artifacts and channel decisions.
