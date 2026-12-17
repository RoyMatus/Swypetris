---
name: android-test-selection
description: Choose risk-based local checks for Swypetris changes and distinguish development checks from final PR and release gates.
---

# Android test selection

Map the changed behavior to a plausible failure and the smallest useful check.

- For Marathon logic, check affected JVM rules and state transitions. Starting levels run from 1 to 15. Use `DifficultyTest` for historical result metadata only.
- For Compose, platform and persistence changes, select relevant instrumentation on an explicit emulator and any coupled JVM rules. For visuals, inspect portrait sizes, aspect ratios and font scales.
- For instruction changes, review the diff, links and consistency. For local tools, exercise focused contracts including negative cases. Avoid Android builds solely for prose or isolated tooling.
- Broaden checks for cross-system risk or unresolved failures. Before retrying, preserve diagnostics and verify the cause.

[TESTING.md](../../../TESTING.md#tdd-for-behavior-changes) owns the development cycle, exceptions and [inventory](../../../TESTING.md#current-verified-inventory). The three-ticket TDD trial is complete. Preserve RED logs and XML before GREEN overwrites them. Record fresh and cached results separately. Coordinate with one heavy-check owner under [AGENTS.md](../../../AGENTS.md).

Use the [host profile](../../../publishing/EXECUTION-PROFILES.md) to set `$workers`. On Windows, select JDK 21 and confirm `$serial` with `adb devices -l` before device work. Pick the relevant example.

```powershell
./tools/Verify-Tests.ps1 -Suite FocusedJvm -TestClass ProgressionTest -JavaHome $jdk -MaxWorkers $workers
./tools/Verify-Tests.ps1 -Suite FocusedAndroid -TestClass StartingLevelTest -Serial $serial -JavaHome $jdk -MaxWorkers $workers
```

[CI.md](../../../publishing/CI.md) owns the final PR and release checks. Review the actual plan from `Invoke-LocalChecks.ps1 -Preview` and its path reasons. Shared or unknown inputs require explicit Full. Keep [supplemental release scenarios](../../../TESTING.md#required-release-scenarios) separate from regression. Only a separate measurement request activates energy collection.
