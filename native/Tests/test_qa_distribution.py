"""Runner command/report regressions; mock compilation and every native launch."""
import contextlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import run_qa


class QADistributionTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="dabin-qa-runner-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.source = self.root / "Sources/DaBin/Fixture.swift"
        self.source.parent.mkdir(parents=True)
        self.source.write_text("struct Fixture {}\n")
        test = self.root / "Tests/SoftwareUpdateTests.swift"
        test.parent.mkdir()
        test.write_text("// Fictional compile input; never compiled or executed.\n")
        inventory = self.root / "scripts/project_inventory.py"
        inventory.parent.mkdir()
        inventory.write_text("# Fictional inventory\n")
        self.commands = []

    def operation(self, arguments, log, timeout):
        command = [str(value) for value in arguments]
        self.commands.append(command)
        if "-o" in command:
            Path(command[command.index("-o") + 1]).write_bytes(b"synthetic compile output")
        if "-emit-module-path" in command:
            Path(command[command.index("-emit-module-path") + 1]).write_bytes(b"synthetic module")
        log.write_text(getattr(self, "native_output", "PASS: mocked runner plumbing only\n"))
        return {"status": "passed", "exitCode": 0, "seconds": 0,
                "log": str(log.relative_to(self.root))}

    def run_channel(self, *arguments, suite="SoftwareUpdateTests", output=None, expected=0):
        self.native_output = output if output is not None else "PASS: mocked runner plumbing only\n"
        (self.root / "Tests" / (suite + ".swift")).write_text("// Fictional input; never compiled or executed.\n")
        with mock.patch.object(run_qa, "ROOT", self.root), \
             mock.patch.object(run_qa, "sources", return_value=[self.source]), \
             mock.patch.object(run_qa, "resources", return_value=[]), \
             mock.patch.object(run_qa, "hashes", return_value={"Sources/DaBin/Fixture.swift": "fixture"}), \
             mock.patch.object(run_qa, "input_snapshot", return_value={"fixture": "unchanged"}), \
             mock.patch.object(run_qa, "capture", return_value="fixture toolchain"), \
             mock.patch.object(run_qa, "operation", side_effect=self.operation), \
             mock.patch.object(run_qa.os, "chdir"), \
             mock.patch.object(sys, "argv", ["run_qa.py", "--only", suite, *arguments]), \
             contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(run_qa.main(), expected)
        return json.loads((self.root / "build/qa/latest-run.json").read_text())

    @staticmethod
    def conditions(command):
        return [command[index + 1] for index, argument in enumerate(command[:-1]) if argument == "-D"]

    def assert_compile_conditions(self, expected):
        commands = [command for command in self.commands if command[:2] == ["xcrun", "swiftc"]]
        self.assertEqual(len(commands), 2, "Production module and test wrapper must both be compiled")
        self.assertTrue(any("-emit-library" in command for command in commands))
        self.assertTrue(any("-lDaBinTestCore" in command for command in commands))
        for command in commands:
            self.assertEqual(self.conditions(command), expected)

    def test_default_stays_direct_for_production_and_test_wrapper(self):
        report = self.run_channel()
        self.assert_compile_conditions(["DABIN_DIRECT_UPDATES"])
        self.assertEqual(report["distribution"], "direct")
        self.assertEqual(report["compileDefinitions"], ["DABIN_DIRECT_UPDATES"])
        self.assertTrue((self.root / "build/qa/latest-run-direct.json").is_file())

    def test_store_release_omits_direct_flag_from_both_compiles(self):
        report = self.run_channel("--distribution", "app-store")
        self.assert_compile_conditions([])
        self.assertEqual(report["distribution"], "app-store")
        self.assertEqual(report["compileDefinitions"], [])
        self.assertIn("no distribution signing", report["runtimeScope"])
        self.assertTrue((self.root / "build/qa/latest-run-app-store.json").is_file())

    def test_store_debug_keeps_debug_without_enabling_direct_updates(self):
        report = self.run_channel("--distribution", "app-store", "--configuration", "Debug")
        self.assert_compile_conditions(["DEBUG"])
        self.assertEqual(report["compileDefinitions"], ["DEBUG"])

    def test_channel_cache_and_latest_reports_cannot_reuse_each_other(self):
        direct = self.run_channel("--distribution", "direct")
        self.commands.clear()
        store = self.run_channel("--distribution", "app-store")
        self.assert_compile_conditions([])
        caches = list((self.root / "build/qa-cache").iterdir())
        self.assertEqual(len(caches), 2)
        self.assertEqual({path.name.split("-", 1)[0] for path in caches}, {"app", "direct"})
        for cache in caches:
            saved = json.loads((cache / "module-ready.json").read_text())
            distribution = saved["inputs"]["distribution"]
            self.assertTrue(cache.name.startswith(distribution + "-"))
            self.assertEqual(saved["inputs"]["compileDefinitions"],
                             ["DABIN_DIRECT_UPDATES"] if distribution == "direct" else [])
        self.assertEqual(json.loads((self.root / "build/qa/latest-run-direct.json").read_text()), direct)
        self.assertEqual(json.loads((self.root / "build/qa/latest-run-app-store.json").read_text()), store)
        reports = list((self.root / "build/qa/runs").glob("*/report.json"))
        self.assertEqual(len(reports), 2)
        self.assertEqual({json.loads(path.read_text())["distribution"] for path in reports}, {"direct", "app-store"})

    def test_exit_zero_without_native_completion_fails_the_overall_report(self):
        report = self.run_channel(suite="WorkspaceWindowTests", output="PASS: an earlier fixture only\n", expected=1)
        suite = next(s for s in report["suites"] if s["name"] == "WorkspaceWindowTests")
        self.assertEqual(suite["status"], "missing_completion")
        self.assertFalse(suite["completionVerified"])
        self.assertEqual(report["status"], "failed")
        self.assertEqual(report["passedSuites"], 0)
        self.assertEqual(report["failedSuites"], 1)

    def test_existing_nonstandard_completion_marker_is_verified_end_to_end(self):
        marker = run_qa.NATIVE_COMPLETION_MARKERS["OutgoingFileBatchTests"]
        report = self.run_channel(suite="OutgoingFileBatchTests", output=marker + "\n")
        suite = next(s for s in report["suites"] if s["name"] == "OutgoingFileBatchTests")
        self.assertEqual(suite["status"], "passed")
        self.assertTrue(suite["completionVerified"])
        self.assertEqual(report["passedSuites"], 1)

    def test_unknown_channel_or_configuration_is_rejected(self):
        for distribution, configuration in (("store-typo", "Release"), ("direct", "release")):
            with self.subTest(distribution=distribution, configuration=configuration), self.assertRaises(ValueError):
                run_qa.compilation_conditions(distribution, configuration)


class NativeCompletionTests(unittest.TestCase):
    def test_every_registered_app_delegate_has_a_post_cleanup_marker(self):
        for name in run_qa.NONFOCUS + run_qa.WINDOW:
            source = (run_qa.ROOT / "Tests" / (name + ".swift")).read_text()
            if "NSApplicationDelegate" not in source:
                continue
            with self.subTest(suite=name):
                self.assertIn(name, run_qa.NATIVE_COMPLETION_MARKERS)
                self.assertIn('print("' + run_qa.NATIVE_COMPLETION_MARKERS[name] + '")', source)
                self.assertRegex(source, r"private var result(?:: Int32)? = 1")

    def test_exact_native_markers_are_required_for_every_registered_delegate(self):
        for name, marker in run_qa.NATIVE_COMPLETION_MARKERS.items():
            for output in ("", "PASS: partial fixture\n", "prefix " + marker, marker + " suffix"):
                with self.subTest(suite=name, output=output):
                    suite = {"name": name, "status": "passed", "exitCode": 0}
                    run_qa.verify_native_completion(suite, output)
                    self.assertEqual(suite["status"], "missing_completion")
                    self.assertFalse(suite["completionVerified"])
            suite = {"name": name, "status": "passed", "exitCode": 0}
            run_qa.verify_native_completion(suite, "earlier diagnostic\n" + marker + "\n")
            self.assertEqual(suite["status"], "passed")
            self.assertTrue(suite["completionVerified"])

    def test_completion_does_not_override_failed_or_timed_out_execution(self):
        for name, marker in run_qa.NATIVE_COMPLETION_MARKERS.items():
            for status in ("failed", "timed_out", "launch_failed"):
                suite = {"name": name, "status": status}
                run_qa.verify_native_completion(suite, marker)
                self.assertEqual(suite["status"], status)

    def test_non_event_loop_suites_keep_their_existing_exit_status(self):
        suite = {"name": "SoftwareUpdateTests", "status": "passed"}
        run_qa.verify_native_completion(suite, "")
        self.assertEqual(suite, {"name": "SoftwareUpdateTests", "status": "passed"})

    def test_native_receipt_requires_explicit_success_and_completed_checks(self):
        self.assertTrue(run_qa.native_receipt_complete({"passed": True, "checks": 1}))
        for value in (None, [], ["passed"], "passed", {}, {"passed": True},
                      {"passed": False, "checks": 10}, {"passed": 1, "checks": 10},
                      {"passed": True, "checks": 0}, {"passed": True, "checks": -1},
                      {"passed": True, "checks": True}, {"passed": True, "checks": "10"}):
            with self.subTest(receipt=value):
                self.assertFalse(run_qa.native_receipt_complete(value))


if __name__ == "__main__":
    unittest.main()
