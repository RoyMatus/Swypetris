"""Pure path routing and test inventory for local verification."""
import re


PACKAGE = "ru.itoltec.swypetris."
SMOKE = "SmokeTest"

# Local-only launchers and diagnostics do not execute in required app CI.
# Their command selection/report/failure behavior is covered by tools/tests.
LOCAL_VERIFICATION_TOOLS = {
    "tools/Verify-Tests.ps1", "tools/Verification.psm1",
    "tools/Get-ExecutionProfile.ps1", "tools/ExecutionProfile.psm1",
    "tools/Invoke-RemoteChecks.ps1",
}

# Private task summaries, handoff, advisory guidance and their offline tests.
# Keep this list exact: delivery orchestration and the gate itself require Full.
ISOLATED_HARNESS_TOOLS = {
    "tools/harness/TaskSummary.psm1", "tools/harness/task-summary-v1.schema.json",
    "tools/harness/HandoffStore.psm1", "tools/Save-TaskHandoff.ps1",
    "tools/Get-TaskGuidance.ps1", "tools/harness/TaskGuidance.psm1",
    "tools/harness/task-guidance-v1.schema.json", "tools/ci/test_harness_workflow.py",
}

# Each entry is deliberately explicit. A new production file gets full regression
# until its dependencies are reviewed and recorded here.
SOURCE_GROUPS = {
    "AndroidGameFeedback.kt": ("feedback",),
    "ActionStyle.kt": ("navigation",),
    "DeveloperContact.kt": ("navigation", "legal"),
    "AppActionButton.kt": ("navigation",),
    "AppUpdates.kt": ("updates",),
    "ContactsScreen.kt": ("navigation", "legal"),
    "Difficulty.kt": ("engine", "settings"),
    "DigitalScore.kt": ("score",),
    "FruitQuantityLabel.kt": ("fruit_quantities",),
    "GameArt.kt": ("visual",),
    "GameBrand.kt": ("visual", "navigation"),
    "GameEngine.kt": ("engine", "line_clear"),
    "GameFeedback.kt": ("feedback",),
    "GameLayout.kt": ("visual",),
    "GameMusic.kt": ("music", "feedback"),
    "GamePalette.kt": ("visual", "settings"),
    "GameResults.kt": ("results", "storage"),
    "GameRules.kt": ("engine", "line_clear"),
    "GameStorage.kt": ("storage",),
    "GameTimer.kt": ("engine", "lifecycle"),
    "GestureController.kt": ("input",),
    "HapticPulse.kt": ("feedback",),
    "HelpScreen.kt": ("navigation", "visual"),
    "LaunchIntro.kt": ("intro",),
    "LaunchIntroMotion.kt": ("intro",),
    "LegalScreen.kt": ("legal",),
    "LineClearAnimation.kt": ("line_clear",),
    "LineClearEffects.kt": ("line_clear",),
    "LogoPieces.kt": ("intro", "visual"),
    "MusicPicker.kt": ("music", "settings"),
    "MusicSelection.kt": ("music", "settings"),
    "MenuTheme.kt": ("music",),
    "MenuSkyMotion.kt": ("visual",),
    "PixelFruit.kt": ("visual", "engine"),
    "PlaylistClock.kt": ("music",),
    "PrivacyScreen.kt": ("legal",),
    "ResultsScreen.kt": ("results",),
    "ScreenDecor.kt": ("visual",),
    "MenuTetrominoBackdrop.kt": ("visual",),
    "SettingsScreen.kt": ("settings",),
    "ShareAppDialog.kt": ("legal", "navigation"),
    "Srs.kt": ("engine",),
    "UpdateCheckPolicy.kt": ("updates",),
    "Placement.kt": ("engine",),
    "VictoryScreen.kt": ("results", "visual"),
    "VictoryMotion.kt": ("results", "visual"),
    "ui/theme/Color.kt": ("visual",),
    "ui/theme/Theme.kt": ("visual",),
    "ui/theme/Type.kt": ("visual",),
}

# Cross-cutting state and composition are intentionally full-regression inputs.
FULL_SOURCES = {
    "LegacyUpdateCleanup.kt",
    "VictoryArtwork.kt", "VictoryFireworks.kt", "VictoryLayout.kt",
    "BackgroundCrop.kt", "BackgroundStore.kt", "BackgroundPicker.kt", "CustomBackground.kt",
    "AbsolutePostcard.kt", "RecordShareAction.kt",
    "GameContent.kt", "GameBoard.kt", "BlockAppearance.kt", "BlockMaterial.kt",
    "ThemeSounds.kt",
    "MainMenu.kt", "MenuAction.kt", "AppNavigation.kt",
    "MenuControlState.kt", "MenuControls.kt", "MenuDialogs.kt", "MenuMotion.kt",
    "MenuProgress.kt", "MenuScene.kt", "MenuSkin.kt", "MenuSurfaces.kt",
    "MenuToggleControls.kt", "MenuUiButtons.kt", "MenuVectorDrawable.kt",
    "WidePalettePicker.kt",
    "RecordHistoryCard.kt", "RecordArtwork.kt",
    "GameSession.kt", "GameTimeline.kt", "GameViewModel.kt", "MainActivity.kt",
    "UpdateFailure.kt", "UpdateApk.kt", "UpdateDownload.kt",
}

GROUP_TESTS = {
    "fruit_quantities": (("FruitQuantityLabelTest",),
                         ("FruitHudEvidenceTest", "MusicSettingsFruitTest", "HudLayeringTest", "BorderlessHudTest",
                          "ResultsHistoryIntegrationTest")),
    "score": ((), ("BorderlessHudTest", "HudLayeringTest", "GameUiTest", "DigitalScoreRenderingTest",
                   "EndlessScoreUiTest")),
    "updates": (("UpdateCheckPolicyTest", "UpdateDownloadTest"), ("AppUpdatesTest", "UpdateCheckTest",
                 "UpdatePersistenceTest", "AutomaticUpdatesTest", "StoreComplianceTest", "UpdateApkTest",
                 "UpdateDeliveryRecoveryTest")),
    "engine": (("DifficultyTest", "GameEngineTest", "GameRulesTest", "SrsTest", "HiddenBufferTest", "LockDelayTest",
                "HoldTest", "PlacementTest", "ScoringTest", "ProgressionTest", "RewardsTest", "VictoryRulesTest",
                "SessionQueueBehaviorSpec"),
               ("GameTimerTest", "GameUiTest", "SessionLifecycleTest", "VictorySessionIntegrationTest",
                "VictoryThemeIntegrationTest", "GameplaySurfaceTest", "BoardInvalidationTest", "NextQueueTest",
                "ConnectedSessionTest", "AbsoluteVictoryIntegrationTest")),
    "input": (("GestureControllerTest", "GestureHoldTest", "HoldTest", "PlacementTest", "ScoringTest",
               "ProgressionTest", "RewardsTest"), ("GestureDensityTest", "GameFeedbackIntegrationTest",
               "HoldIntegrationTest", "GameUiTest")),
    "line_clear": (("LineClearAnimationTest", "GameEngineTest", "GameRulesTest"), ("LineClearUiTest", "GameUiTest")),
    "feedback": (("GameFeedbackTest",), ("GameFeedbackIntegrationTest", "MusicIntegrationTest",
                  "ThemeSoundIntegrationTest")),
    "music": (("PlaylistClockTest",), ("MusicIntegrationTest", "MusicSettingsFruitTest", "MenuPreparationTest",
               "ThemeSoundIntegrationTest")),
    "storage": (("RecordHistoryTest", "SessionQueueBehaviorSpec"),
                ("MigrationTest", "SessionLifecycleTest", "SessionWriteTest", "ResultsIntegrationTest",
                 "ConnectedSessionTest", "HistoryCacheTest", "AbsoluteVictoryIntegrationTest",
                 "ResultsHistoryIntegrationTest")),
    "lifecycle": (("SessionQueueBehaviorSpec",), ("ForegroundUiTest", "SessionLifecycleTest", "GameUiTest",
                   "AnimationFocusTest")),
    "navigation": ((), ("BrandNavigationTest", "GameUiTest", "ForegroundUiTest", "MenuEdgeToEdgeTest",
                        "ContactsAboutTest", "ShareDialogInteractionTest", "MenuThemeSwipeTest",
                        "MenuControlSkinTest")),
    "intro": (("LaunchIntroMotionTest",), ("LaunchIntroTest", "LaunchIntroRecreationTest", "AnimationFocusTest")),
    "visual": (("GameLayoutTest", "MenuSkyMotionTest", "VictoryMotionTest"),
               ("HelpHudTest", "GameUiTest", "VictoryThemeIntegrationTest", "MenuSkyTest", "MaterialRenderingTest",
                "ConnectedMaterialRenderingTest", "BackgroundRenderingTest", "MenuThemeAcceptanceTest",
                "DigitalScoreRenderingTest", "HudLayeringTest", "BorderlessHudTest", "MenuLauncherTest",
                "NextQueueTest")),
    "settings": (("DifficultyTest", "PlaylistClockTest"),
                 ("GameUiTest", "MusicSettingsFruitTest", "StatisticsResetTest", "VibrationSettingsTest",
                  "StartingLevelTest", "AppearanceSettingsTest", "WidePalettePickerTest")),
    "legal": ((), ("LegalScreenTest", "PublicationTest", "ShareAppTest", "ShareDialogInteractionTest",
                   "ContactsAboutTest")),
    "results": (("RecordHistoryTest", "VictoryRulesTest", "VictoryMotionTest"),
                ("ResultsIntegrationTest", "VictorySessionIntegrationTest", "VictoryThemeIntegrationTest",
                 "AnimationFocusTest", "AbsoluteVictoryUiTest", "AbsoluteVictoryIntegrationTest",
                 "ResultsHistoryIntegrationTest", "RoundRecordSharingTest", "RecordShareFailureTest",
                 "EndlessScoreUiTest")),
}


MAIN = "app/src/main/java/ru/itoltec/swypetris/"
DEVICE = "app/src/androidTest/java/ru/itoltec/swypetris/"
UNIT = "app/src/test/java/ru/itoltec/swypetris/"
GITHUB_TOOLS = {"tools/GitHub-Api.psm1", "tools/Update-Issue.ps1",
                "tools/Manage-PullRequest.ps1", "tools/Sync-IssueProject.ps1"}
HELPERS = {
    "ArtworkLayerAssertions": ("artworkAlpha", "assertArtworkAbove"),
    "HoldMaterialAssertions": ("HoldMaterialAssertions",),
    "ThemeSoundAudition": ("ThemeSoundAudition",),
}
# These are obligations for a separate phase, never ordinary class filters.
SUPPLEMENTAL = {
    "FireworkRenderingTest#exportsDeterministicBoundaryFrames": ("prepublication", "fireworkPhase=release-<version>"),
    "MaterialFrameEvidenceTest#realActivityFrames": ("prepublication", "materialFrames=true"),
    "MenuFrameEvidenceTest#realMenuFrames": ("prepublication", "menuFrames=true"),
    "SignedUpdateScenarioTest#liveGitHubDownloadChecksSignerBeforeInstaller":
        ("postpublication", "signedUpdateVersion=<published-version>"),
}
ENERGY = "EnergyScenarioTest#gameplay"
EXCLUDED = {ENERGY, *SUPPLEMENTAL}
APP_STAGES = ["quality", "quality-reports", "sonar", "install-debug", "launcher-smoke", "android"]


def discover(sources):
    """Parse the supported Kotlin layout. Never infer a runnable class from a filename alone."""
    android, jvm, consumers, unresolved = {}, {}, {}, []
    for path, text in sorted(sources.items()):
        prefix = DEVICE if path.startswith(DEVICE) else UNIT
        name = path.removeprefix(prefix).removesuffix(".kt")
        # A commented-out test must not turn a helper into a runnable filter.
        text = re.sub(r"(?s)/\*.*?\*/|//[^\n]*", "", text)
        methods = re.findall(r"(?m)^\s*@Test\s+fun\s+(\w+)", text)
        if not methods and "@Test" not in text and "BehaviorSpec" not in text:
            continue
        if not (re.fullmatch(r"[A-Za-z]\w*", name) and
                re.search(r"(?m)^package ru\.itoltec\.swypetris\s*$", text) and
                re.search(rf"(?m)^class {name}\b", text) and
                len(methods) == len(re.findall(r"@Test\b", text))):
            unresolved.append(path)
            continue
        if prefix == UNIT and "BehaviorSpec" in text:
            methods = re.findall(r'Then\("([^"\n]+)"\)', text)
        if not methods or len(set(methods)) != len(methods):
            unresolved.append(path)
            continue
        (android if prefix == DEVICE else jvm)[name] = sorted(methods)
    # Instrumentation filters operate on whole classes. A mixed or renamed
    # opt-in fixture requires review before it can ever be a focused filter.
    special = {case.split("#")[0] for case in EXCLUDED}
    for name in sorted(special.intersection(android)):
        if any(f"{name}#{method}" not in EXCLUDED for method in android[name]):
            unresolved.append(DEVICE + name + ".kt")
    ordinary = sorted(android.keys() - special)
    for helper, symbols in HELPERS.items():
        pattern = re.compile(r"\b(?:" + "|".join(symbols) + r")\b")
        if DEVICE + helper + ".kt" in sources:
            consumers[helper] = [name for name in ordinary if pattern.search(sources[DEVICE + name + ".kt"])]
    return dict(android=android, jvm=jvm, ordinary=ordinary, helpers=consumers, unresolved=unresolved)


def normalize(raw):
    path = raw.replace("\\", "/").removeprefix("./")
    if ":" in path or any(piece in {"", ".", ".."} for piece in path.split("/")):
        return "unresolved-change-set"
    return path


def route(path, inventory):
    name = path.rsplit("/", 1)[-1]
    if path.startswith((".agents/", ".codex/")) or (path.endswith(".md") and not path.startswith("app/")):
        return "docs", (), ()
    if path.startswith("tools/release/"):
        return "release-tools", (), ()
    if path in LOCAL_VERIFICATION_TOOLS | GITHUB_TOOLS | ISOLATED_HARNESS_TOOLS or path.startswith("tools/tests/"):
        return "local-tools", (), ()
    if path.startswith(UNIT) and path.endswith(".kt"):
        cls = path[len(UNIT):-3]
        if cls in inventory["jvm"]:
            return "jvm-test", (cls,), ()
    if path.startswith(DEVICE) and path.endswith(".kt"):
        cls = path[len(DEVICE):-3]
        if cls in inventory["ordinary"]:
            return "android-test", (), (cls,)
        if cls in inventory["android"]:
            return "opt-in-only", (), ()
        if inventory["helpers"].get(cls):
            return "helper-consumers", (), inventory["helpers"][cls]
    groups = ()
    if path.startswith(MAIN):
        if path not in inventory.get("production", ()):
            return "shared-or-unknown", (), ()
        groups = SOURCE_GROUPS.get(path[len(MAIN):], ())
    elif path.startswith("app/src/main/res/raw/"):
        groups = ("visual" if name == "menu_sky_registration.json" else
                  "music" if name.endswith(".ogg") else "feedback",)
    elif re.match(r"app/src/main/res/drawable(?:-[^/]+)?/", path):
        groups = ("visual", "intro")
    elif path.startswith("app/src/main/assets/"):
        groups = ("legal" if "privacy" in name or "license" in path or "legal" in name else
                  "music" if "music" in name else "visual",)
    if not groups:
        return "shared-or-unknown", (), ()
    unit = {t for g in groups for t in GROUP_TESTS[g][0]}
    device = {t for g in groups for t in GROUP_TESTS[g][1]}
    return "groups:" + ",".join(groups), unit, device


def stage_ids(mode, tools):
    stages = ["whitespace"]
    if mode != "none":
        stages.append("source-inventory")
    if tools or mode == "full":
        stages.extend(["python", "pester"])
    if mode != "none":
        stages.extend(APP_STAGES)
    return stages


def build_plan(paths, inventory, purpose="PR"):
    if purpose not in {"PR", "Full"}:
        raise ValueError("Unsupported verification purpose")
    paths = sorted({normalize(path) for path in paths}) or ["unresolved-change-set"]
    full = purpose == "Full"
    local = release = windows = ci = False
    unit, device, reasons = set(), set(), []
    for path in paths:
        reason, jvm, android = route(path, inventory)
        if reason == "shared-or-unknown":
            full = True
        elif reason in {"local-tools", "release-tools"}:
            local = True
            release |= reason == "release-tools"
            windows |= release or path.startswith("tools/tests/") or path in ISOLATED_HARNESS_TOOLS
            ci |= path == "tools/Invoke-RemoteChecks.ps1"
        elif reason != "docs":
            device.add(SMOKE)
            device.update(android)
            unit.update(jvm)
        reasons.append(dict(path=path, reason=reason, jvm=sorted(jvm), android=sorted(android)))
    missing = sorted(device.difference(inventory["ordinary"]) | unit.difference(inventory["jvm"]))
    if device and (missing or inventory["unresolved"] or ISOLATED_HARNESS_TOOLS.intersection(paths)):
        full = True
    mode = "full" if full else "selected" if device else "none"
    stages = stage_ids(mode, local)
    selection = dict(mode=mode, android="" if full else ",".join(PACKAGE + c for c in sorted(device)),
                     jvm=",".join(PACKAGE + c for c in sorted(unit) if c in inventory["jvm"]),
                     github_scripts=str(local).lower(), release_scripts=str(release).lower(),
                     ci_scripts=str(ci or full).lower(), windows_release_tools=str(windows or full).lower())
    return dict(schema=1, purpose=purpose, paths=paths, reasons=reasons, selection=selection,
                requiresFull=full, missing=missing, stages=stages, inventory=inventory,
                exclusions={PACKAGE + case: "explicit-energy-only" if case == ENERGY else "release-only"
                            for case in sorted(EXCLUDED)},
                supplemental=[dict(case=PACKAGE + case, phase=phase, argument=argument)
                              for case, (phase, argument) in SUPPLEMENTAL.items()],
                evidence=dict(logs=[s + ".log" for s in stages], jvm="all" if mode != "none" else "none",
                              android=mode, quality=["build", "lint", "detekt", "jacoco", "sonar-quality-gate"]
                              if mode != "none" else []))
