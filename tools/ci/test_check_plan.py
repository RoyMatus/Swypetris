"""Independent policy examples. No Gradle, device or network access."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from check_plan import DEVICE, MAIN, UNIT, build_plan, discover
from select_checks import changed_paths, inventory, GROUP_TESTS, FULL_SOURCES, SOURCE_GROUPS

FULL = ["whitespace", "source-inventory", "python", "pester", "quality",
        "quality-reports", "sonar", "install-debug", "launcher-smoke", "android"]


class PlanTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.inv = inventory(Path.cwd())

    def plan(self, *paths, purpose="PR"):
        return build_plan(paths, self.inv, purpose)

    def test_explanation_and_order_are_stable(self):
        paths = ["README.md", MAIN + "DigitalScore.kt", "tools/Update-Issue.ps1"]
        plan = self.plan(*paths)
        self.assertEqual(1, plan["schema"])
        self.assertEqual("PR", plan["purpose"])
        self.assertEqual(sorted(paths), [r["path"] for r in plan["reasons"]])
        self.assertEqual(FULL, plan["stages"])
        self.assertEqual("all", plan["evidence"]["jvm"])
        self.assertEqual("selected", plan["evidence"]["android"])
        self.assertIn("SmokeTest", plan["selection"]["android"])
        self.assertFalse(plan["requiresFull"])
        self.assertEqual(json.loads(json.dumps(plan)), self.plan(*reversed(paths), "README.md"))
        self.assertEqual(plan, self.plan(*(p.replace("/", "\\") for p in paths)))

    def test_documentation_local_tools_and_explicit_full(self):
        self.assertEqual(["whitespace"], self.plan("README.md")["stages"])
        self.assertEqual(["whitespace", "python", "pester"], self.plan("tools/Verification.psm1")["stages"])
        self.assertEqual(FULL, self.plan("README.md", purpose="Full")["stages"])
        with self.assertRaises(ValueError):
            self.plan("README.md", purpose="Preview")

    def test_real_inventory_and_reviewed_full_only_classes(self):
        self.assertFalse(self.inv["unresolved"])
        self.assertEqual(248, sum(map(len, self.inv["android"].values())))
        self.assertEqual(185, sum(map(len, self.inv["jvm"].values())))
        # The background picker, crop and storage owners require Full.
        # SmokeTest is added by every selected app route.
        covered = set().union(*(names for _, names in GROUP_TESTS.values()))
        self.assertEqual({"SmokeTest", "BackgroundPickerTest", "BackgroundUiTest", "BackgroundStorageTest"},
                         set(self.inv["ordinary"]) - covered)
        self.assertTrue(covered <= set(self.inv["ordinary"]))
        self.assertEqual(set(SOURCE_GROUPS) | FULL_SOURCES,
                         {p.relative_to(MAIN).as_posix() for p in Path(MAIN).rglob("*.kt")})

    def test_unresolved_changes_cannot_reduce_scope(self):
        for path in ["", "tools/tests/../unknown", "C:/bad.md", "tools/new.ps1",
                     DEVICE + "IsolatedStorageRule.kt", DEVICE + "MissingTest.kt",
                     UNIT + "nested/RewardsTest.kt", MAIN + "UpdateInstaller.kt",
                     "app/src/main/AndroidManifest.xml", "tools/Invoke-LocalChecks.ps1"]:
            with self.subTest(path=path):
                plan = self.plan(path, MAIN + "DigitalScore.kt", "AGENTS.md")
                self.assertTrue(plan["requiresFull"])
                self.assertEqual("", plan["selection"]["android"])
                self.assertEqual(FULL, plan["stages"])
        self.assertTrue(self.plan()["requiresFull"])

    def test_special_inputs_are_phase_specific_and_energy_is_never_activated(self):
        plan = self.plan(DEVICE + "SignedUpdateScenarioTest.kt")
        self.assertEqual("ru.itoltec.swypetris.SmokeTest", plan["selection"]["android"])
        phases = {item["argument"].split("=")[0]: item["phase"] for item in plan["supplemental"]}
        self.assertEqual(dict(fireworkPhase="prepublication", materialFrames="prepublication",
                              menuFrames="prepublication", signedUpdateVersion="postpublication"), phases)
        self.assertEqual(5, len(plan["exclusions"]))
        self.assertNotIn("energyScenario=true", json.dumps(plan))

    def test_declaration_drift_and_missing_consumer_require_full(self):
        path = DEVICE + "ExampleTest.kt"
        source = "package ru.itoltec.swypetris\nclass ExampleTest {\n@Test fun reads() {}\n}"
        smoke = DEVICE + "SmokeTest.kt"
        def inspect(text):
            return build_plan([path], discover({path: text, smoke: source.replace("ExampleTest", "SmokeTest")}))
        self.assertEqual("selected", inspect(source)["selection"]["mode"])
        for bad in (source.replace("ExampleTest", "Wrong"), source.replace("@Test", "@Test(timeout=1)"),
                    source.replace("fun reads", "fun reads() {}\n@Test fun reads"),
                    source.replace("@Test", "// @Test")):
            self.assertTrue(inspect(bad)["requiresFull"])
        self.assertTrue(build_plan([DEVICE + "ThemeSoundAudition.kt"], discover({}))["requiresFull"])

    def test_an_opt_in_class_cannot_become_an_ordinary_filter_by_accident(self):
        path = DEVICE + "EnergyScenarioTest.kt"
        sources = {
            path: "package ru.itoltec.swypetris\nclass EnergyScenarioTest {\n@Test fun gameplay() {}\n@Test fun extra() {}\n}",
            DEVICE + "SmokeTest.kt": "package ru.itoltec.swypetris\nclass SmokeTest {\n@Test fun starts() {}\n}",
        }
        plan = build_plan([path], discover(sources))
        self.assertIn(path, plan["inventory"]["unresolved"])
        self.assertTrue(plan["requiresFull"])
        self.assertEqual("", plan["selection"]["android"])

    def test_deleted_known_production_source_is_not_a_narrow_route(self):
        partial = dict(self.inv, production=[])
        self.assertTrue(build_plan([MAIN + "GameMusic.kt"], partial)["requiresFull"])

    def test_rename_includes_deleted_source_and_new_document(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            def git(*args):
                return subprocess.check_output(["git", "-C", tmp, *args], stderr=subprocess.PIPE)
            git("init", "-b", "main")
            (root / "old.kt").write_text("unchanged")
            git("add", "old.kt")
            commit = ["-c", "user.name=Fixture", "-c", "user.email=t@example.invalid", "commit", "-m", "fixture"]
            git(*commit)
            git("mv", "old.kt", "notes.md")
            git(*commit)
            paths = changed_paths("HEAD^", "HEAD", root)
            self.assertEqual(["notes.md", "old.kt"], sorted(paths))
            self.assertEqual(FULL, self.plan(*paths)["stages"])
