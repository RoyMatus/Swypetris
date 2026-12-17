# <Concrete English outcome>

## Request and evidence

<Describe the observed problem, dated source or log, remaining uncertainty and expected outcome. Keep unrelated behavior unchanged.>

**Owned scope** — <comma-separated literal repository-relative paths>

<Identify excluded systems, the original GitHub author, delivery owner RoyMatus, native parent, queue position and actual technical blockers. Use standalone when applicable.>

## Acceptance and verification

- [ ] <Observable behavior, edge cases and boundaries preserved.>
- [ ] <Risk, selected local check, pass condition and evidence location.>
- [ ] <Observed behavioral RED, GREEN and verification after refactoring, or justified exception with alternative checks under [TESTING.md](../../TESTING.md#tdd-for-behavior-changes).>
- [ ] <Verified PR head, current main base, required mode, and any separate release obligations.>
- [ ] <Merge SHA, completed closure, exactly one completion comment and verified Done card.>

## Coordination

<Choose Work Type, Priority, labels and milestone from evidence. Explain unavailable fields. Verify Project owner and global ID, preview the scoped write and record the re-read result.>

Start in Backlog. Move to In Progress at execution and Testing during final verification. Return to In Progress for rework. Preserve On Hold until resumed. Record cancellation with its reason and `not_planned`.

<Identify linked branch, worktree, actual owner and delivery route. Use a separate completion PR with `Closes #N` by default. Keep the issue open during preparatory merges with `-KeepOpenIssueNumbers N`. For an approved integrated pilot, link the registration, tested contribution and final combined PR.>

<Report stale evidence, handoff gaps and outstanding risks. Follow the [delivery workflow](../DEVELOPMENT-WORKFLOW.md).>
