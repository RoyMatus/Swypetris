"""Regression cases for CI path classification and report validation."""

import tempfile
import unittest
from pathlib import Path

from select_checks import FULL_SOURCES, GROUP_TESTS, SOURCE_GROUPS, LOCAL_VERIFICATION_TOOLS, select
from verify_android_results import verify


class SelectionTests(unittest.TestCase):
    def test_shared_inputs_always_require_tool_regression(self):
        for path in ("app/src/main/AndroidManifest.xml", "tools/Invoke-LocalChecks.ps1",
                     "gradle.properties", "unknown", "tools/ci/check_plan.py"):
            with self.subTest(path=path):
                result = select([path])
                self.assertEqual("full", result["mode"])
                self.assertEqual("true", result["ci_scripts"])
                self.assertEqual("true", result["windows_release_tools"])

    def test_direct_production_regressions(self):
        for source, expected in {
            "DigitalScore": {"DigitalScoreRenderingTest"},
            "ShareAppDialog": {"ShareDialogInteractionTest"},
            "GameStorage": {"ConnectedSessionTest"},
            "AppUpdates": {"StoreComplianceTest", "AutomaticUpdatesTest"},
        }.items():
            with self.subTest(source=source):
                result = select([f"app/src/main/java/ru/itoltec/swypetris/{source}.kt"])
                self.assertEqual("selected", result["mode"])
                self.assertTrue(expected <= {item.split(".")[-1] for item in result["android"].split(",")})

    def test_helpers_route_to_consumers_and_opt_ins_never_become_filters(self):
        for source, expected in {
            "ArtworkLayerAssertions": {"BackgroundRenderingTest", "HudLayeringTest", "NextQueueTest"},
            "HoldMaterialAssertions": {"BorderlessHudTest"},
            "ThemeSoundAudition": {"ThemeSoundIntegrationTest"},
            "FireworkRenderingTest": set(), "MaterialFrameEvidenceTest": set(),
            "MenuFrameEvidenceTest": set(), "SignedUpdateScenarioTest": set(),
            "EnergyScenarioTest": set(),
        }.items():
            with self.subTest(source=source):
                result = select([f"app/src/androidTest/java/ru/itoltec/swypetris/{source}.kt"])
                actual = {item.split(".")[-1] for item in result["android"].split(",")}
                self.assertNotIn(source, actual)
                self.assertTrue(expected | {"SmokeTest"} <= actual)

    def test_fruit_quantity_labels_cover_formatting_and_rendered_hud(self):
        result = select(["app/src/main/java/ru/itoltec/swypetris/FruitQuantityLabel.kt"])
        self.assertEqual("selected", result["mode"])
        self.assertIn("ru.itoltec.swypetris.FruitQuantityLabelTest", result["jvm"].split(","))
        for name in ("FruitHudEvidenceTest", "MusicSettingsFruitTest", "HudLayeringTest", "BorderlessHudTest", "SmokeTest"):
            self.assertIn("ru.itoltec.swypetris." + name, result["android"].split(","))

    def test_docs_and_ai_instructions_need_no_tests(self):
        result = select(["README.md", "AGENTS.md", ".agents/skills/demo/SKILL.md", ".codex/agents/scout.toml"])
        self.assertEqual("none", result["mode"])
        self.assertEqual("", result["android"])

    def test_windows_release_tools_path_selection(self):
        for path in ("tools/release/Build-Release.ps1", "tools/tests/Release-Verification.Tests.ps1",
                     "tools/ci/select_checks.py", ".github/workflows/ci.yml", "unresolved-change-set"):
            with self.subTest(path=path):
                self.assertEqual("true", select([path])["windows_release_tools"])
        for path in ("README.md", "tools/release/README.md", "AGENTS.md",
                     "app/src/main/java/ru/itoltec/swypetris/GameEngine.kt"):
            with self.subTest(path=path):
                self.assertEqual("false", select([path])["windows_release_tools"])

    def test_app_groups_combine_and_add_smoke(self):
        result = select([
            "app/src/main/java/ru/itoltec/swypetris/GameMusic.kt",
            "app/src/main/java/ru/itoltec/swypetris/GameEngine.kt",
        ])
        self.assertEqual("selected", result["mode"])
        self.assertIn("ru.itoltec.swypetris.GameEngineTest", result["jvm"])
        self.assertIn("ru.itoltec.swypetris.MusicIntegrationTest", result["android"])
        self.assertIn("ru.itoltec.swypetris.SmokeTest", result["android"])

    def test_unknown_and_shared_inputs_get_full_regression(self):
        self.assertEqual("full", select(["app/src/main/java/ru/itoltec/swypetris/NewFeature.kt"])["mode"])
        self.assertEqual("full", select(["app/src/main/java/ru/itoltec/swypetris/new/GameEngine.kt"])["mode"])
        self.assertEqual("full", select(["app/build.gradle.kts"])["mode"])
        workflow = select([".github/workflows/ci.yml"])
        self.assertEqual("full", workflow["mode"])
        self.assertEqual("true", workflow["ci_scripts"])

    def test_menu_audio_changes_cover_asynchronous_preparation(self):
        for source in ("GameMusic.kt", "MenuTheme.kt"):
            with self.subTest(source=source):
                result = select(["app/src/main/java/ru/itoltec/swypetris/" + source])
                self.assertEqual("selected", result["mode"])
                self.assertIn("ru.itoltec.swypetris.MenuPreparationTest", result["android"].split(","))

    def test_update_policy_changes_cover_durable_asynchronous_writes(self):
        for source in ("AppUpdates.kt", "UpdateCheckPolicy.kt"):
            with self.subTest(source=source):
                result = select(["app/src/main/java/ru/itoltec/swypetris/" + source])
                self.assertEqual("selected", result["mode"])
                self.assertIn("ru.itoltec.swypetris.UpdatePersistenceTest", result["android"].split(","))

    def test_full_mode_discards_accumulated_android_filter_in_any_path_order(self):
        paths = ["app/src/main/java/ru/itoltec/swypetris/GameEngine.kt",
                 "app/src/androidTest/java/ru/itoltec/swypetris/AbsoluteVictoryUiTest.kt",
                 "app/src/main/AndroidManifest.xml"]
        for changes in (paths, list(reversed(paths))):
            with self.subTest(changes=changes):
                result = select(changes)
                self.assertEqual("full", result["mode"])
                self.assertEqual("", result["android"])

    def test_digital_score_runs_layout_and_pixel_checks(self):
        result = select(["app/src/main/java/ru/itoltec/swypetris/DigitalScore.kt"])
        self.assertEqual("selected", result["mode"])
        for name in ("BorderlessHudTest", "HudLayeringTest", "GameUiTest", "SmokeTest"):
            self.assertIn("ru.itoltec.swypetris." + name, result["android"].split(","))

    def test_settings_changes_cover_vibration_and_existing_flows(self):
        for source in ("SettingsScreen.kt", "Difficulty.kt", "GamePalette.kt"):
            with self.subTest(source=source):
                result = select(["app/src/main/java/ru/itoltec/swypetris/" + source])
                self.assertEqual("selected", result["mode"])
                for name in ("StartingLevelTest", "VibrationSettingsTest", "GameUiTest", "MusicSettingsFruitTest",
                             "StatisticsResetTest", "SmokeTest"):
                    self.assertIn("ru.itoltec.swypetris." + name, result["android"].split(","))

    def test_tools_use_own_checks(self):
        result = select(["tools/GitHub-Api.psm1", "tools/Sync-IssueProject.ps1", "tools/release/Build-Release.ps1"])
        self.assertEqual("none", result["mode"])
        self.assertEqual("true", result["github_scripts"])
        self.assertEqual("true", result["release_scripts"])
        self.assertEqual("false", result["ci_scripts"])

    def test_ci_scripts_require_pipeline_regression(self):
        result = select(["tools/ci/run_android_checks.sh"])
        self.assertEqual("full", result["mode"])
        self.assertEqual("true", result["ci_scripts"])

    def test_local_verification_tools_run_behavior_checks_without_android(self):
        for path in LOCAL_VERIFICATION_TOOLS:
            with self.subTest(path=path):
                result = select([path])
                self.assertEqual("none", result["mode"])
                self.assertEqual("true", result["github_scripts"])
                self.assertEqual("", result["android"])

    def test_release_helper_alone_runs_behavior_checks_and_syntax(self):
        result = select(["tools/release/Release-Verification.ps1"])
        self.assertEqual("none", result["mode"])
        self.assertEqual("true", result["github_scripts"])
        self.assertEqual("true", result["release_scripts"])

    def test_local_tools_cannot_mask_app_changes_or_unknown_tools(self):
        for path in ("tools/NewTool.ps1", "app/src/main/AndroidManifest.xml", "tools/ci/select_checks.py"):
            with self.subTest(path=path):
                self.assertEqual("full", select(["tools/Verify-Tests.ps1", path])["mode"])
        result = select(["tools/Verify-Tests.ps1", "app/src/main/java/ru/itoltec/swypetris/GameEngine.kt"])
        self.assertEqual("selected", result["mode"])
        self.assertIn("SmokeTest", result["android"])

    def test_gradle_and_quality_config_require_full_checks(self):
        for path in ("build.gradle.kts", "settings.gradle.kts", "gradle.properties",
                     "gradle/wrapper/gradle-wrapper.properties", "config/detekt/detekt.yml",
                     "app/src/main/res/values/strings.xml"):
            with self.subTest(path=path):
                self.assertEqual("full", select([path])["mode"])

    def test_menu_sky_changes_run_motion_and_artwork_checks(self):
        for path in (
            "app/src/main/java/ru/itoltec/swypetris/MenuSkyMotion.kt",
            "app/src/main/java/ru/itoltec/swypetris/GameArt.kt",
            "app/src/main/res/drawable-nodpi/menu_cloud_day_0.png",
            "app/src/main/res/raw/menu_sky_registration.json",
        ):
            with self.subTest(path=path):
                result = select([path])
                self.assertEqual("selected", result["mode"])
                self.assertIn("ru.itoltec.swypetris.MenuSkyMotionTest", result["jvm"].split(","))
                self.assertIn("ru.itoltec.swypetris.MenuSkyTest", result["android"].split(","))

    def test_test_change_runs_itself_and_smoke(self):
        result = select(["app/src/test/java/ru/itoltec/swypetris/RewardsTest.kt"])
        self.assertEqual("selected", result["mode"])
        self.assertIn("RewardsTest", result["jvm"])
        self.assertIn("SmokeTest", result["android"])

    def test_all_current_sources_are_classified(self):
        source_dir = Path("app/src/main/java/ru/itoltec/swypetris")
        paths = {file.relative_to(source_dir).as_posix() for file in source_dir.rglob("*.kt")}
        self.assertFalse(paths - SOURCE_GROUPS.keys() - FULL_SOURCES)

    def test_shared_material_owner_requires_full_regression(self):
        result = select(["app/src/main/java/ru/itoltec/swypetris/BlockMaterial.kt"])
        self.assertEqual("full", result["mode"])
        self.assertEqual("", result["android"])

    def test_mapped_test_classes_exist(self):
        unit_dir = Path("app/src/test/java/ru/itoltec/swypetris")
        device_dir = Path("app/src/androidTest/java/ru/itoltec/swypetris")
        for unit, device in GROUP_TESTS.values():
            for name in unit:
                self.assertTrue((unit_dir / f"{name}.kt").is_file(), name)
            for name in device:
                self.assertTrue((device_dir / f"{name}.kt").is_file(), name)


class AndroidReportTests(unittest.TestCase):
    def test_rejects_missing_selected_class(self):
        with tempfile.TemporaryDirectory() as temporary:
            report = Path(temporary) / "TEST-device.xml"
            report.write_text('<testsuite><testcase classname="ru.itoltec.swypetris.SmokeTest" name="smoke"/></testsuite>')
            verify("selected", "ru.itoltec.swypetris.SmokeTest", Path(temporary))
            with self.assertRaises(ValueError):
                verify("selected", "ru.itoltec.swypetris.GameUiTest", Path(temporary))


if __name__ == "__main__":
    unittest.main()
