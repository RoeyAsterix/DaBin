"""Runner command/report regressions; mock compilation and every native launch."""
import contextlib
import io
import json
from pathlib import Path
import plistlib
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
        for helper in ("check_architecture.py", "swift_source_scan.py"):
            (inventory.parent / helper).write_text("# Fictional architecture helper\n")
        self.commands = []
        self.timeouts = []
        self.environments = []
        self.bundle_launches = []

    def operation(self, arguments, log, timeout, environment=None):
        command = [str(value) for value in arguments]
        self.commands.append(command)
        self.timeouts.append((command, timeout))
        self.environments.append((command, environment))
        if "-o" in command:
            Path(command[command.index("-o") + 1]).write_bytes(b"synthetic compile output")
        if "-emit-module-path" in command:
            Path(command[command.index("-emit-module-path") + 1]).write_bytes(b"synthetic module")
        output = getattr(self, "native_output", "PASS: mocked runner plumbing only\n")
        if command[0] == "/usr/bin/open":
            app = Path(command[-1])
            info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            environment = dict(command[index + 1].split("=", 1)
                               for index, argument in enumerate(command[:-1]) if argument == "--env")
            self.bundle_launches.append({
                "name": app.name, "info": info, "environment": environment,
                "binary": (app / "Contents/MacOS" / info["CFBundleExecutable"]).read_bytes(),
                "libraries": {path.name: path.read_bytes() for path in (app / "Contents/Frameworks").iterdir()},
            })
            # Simulate the owned child, including its separate stdout and receipt.
            # Never invoke Launch Services, signing, a compiler, or a native app.
            Path(command[command.index("--stdout") + 1]).write_text(output)
            receipt = self.native_receipt
            if receipt is not None:
                Path(environment["DABIN_QA_RESULT_PATH"]).write_text(
                    receipt if isinstance(receipt, str) else json.dumps(receipt))
            output = ""
        log.write_text(output)
        return {"status": "passed", "exitCode": 0, "seconds": 0,
                "log": str(log.relative_to(self.root))}

    def run_channel(self, *arguments, suite="SoftwareUpdateTests", output=None, expected=0, receipt=None,
                    fixture_source="// Fictional input; never compiled or executed.\n"):
        self.native_output = output if output is not None else "PASS: mocked runner plumbing only\n"
        self.native_receipt = receipt
        (self.root / "Tests" / (suite + ".swift")).write_text(fixture_source)
        with mock.patch.object(run_qa, "ROOT", self.root), \
             mock.patch.object(run_qa, "sources", return_value=[self.source]), \
             mock.patch.object(run_qa, "resources", return_value=[]), \
             mock.patch.object(run_qa, "hashes", return_value={"Sources/DaBin/Fixture.swift": "fixture"}), \
             mock.patch.object(run_qa, "input_snapshot", return_value={"fixture": "unchanged"}), \
             mock.patch.object(run_qa, "inspect_architecture", return_value={
                 "status": "passed", "findings": [], "sourceFingerprint": "fixture",
             }), \
             mock.patch.object(run_qa, "capture", return_value="fixture toolchain"), \
             mock.patch.object(run_qa, "operation", side_effect=self.operation), \
             mock.patch.object(run_qa.subprocess, "run"), \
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
            frameworks = [command[index + 1] for index, argument in enumerate(command[:-1]) if argument == "-framework"]
            self.assertEqual(frameworks.count("AVKit"), 1,
                             "Core and wrapper must explicitly load VideoPlayer's native AVPlayerView superclass")

    def test_default_stays_direct_for_production_and_test_wrapper(self):
        report = self.run_channel()
        self.assert_compile_conditions(["DABIN_DIRECT_UPDATES"])
        self.assertEqual(report["distribution"], "direct")
        self.assertEqual(report["compileDefinitions"], ["DABIN_DIRECT_UPDATES"])
        self.assertTrue((self.root / "build/qa/latest-run-direct.json").is_file())
        self.assertEqual(report["compilationTimeoutSeconds"], 300)
        self.assertEqual(report["executableTimeoutSeconds"], 180)

    def test_compile_deadline_changes_only_compilations(self):
        report = self.run_channel("--compile-timeout", "900", "--timeout", "7")
        self.assertEqual([limit for command, limit in self.timeouts if command[:2] == ["xcrun", "swiftc"]], [900, 900])
        self.assertEqual([limit for command, limit in self.timeouts if command[0].endswith("/SoftwareUpdateTests")], [7])
        self.assertEqual(report["compilationTimeoutSeconds"], 900)
        self.assertEqual(report["executableTimeoutSeconds"], 7)
        self.assertEqual(report["productionModule"]["timeoutSeconds"], 900)
        suite = next(suite for suite in report["suites"] if suite["name"] == "SoftwareUpdateTests")
        self.assertEqual(suite["compile"]["timeoutSeconds"], 900)

    def test_invalid_compile_deadlines_fail_before_launch(self):
        for limit in ("0", "-1"):
            with self.subTest(limit=limit), contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as raised:
                self.run_channel("--compile-timeout", limit)
            self.assertEqual(raised.exception.code, 2)
        self.assertEqual(self.commands, [])

    def test_explicit_new_report_contains_this_invocations_terminal_result(self):
        destination = self.root / "owned-report.json"
        report = self.run_channel("--report-output", str(destination))
        self.assertEqual(json.loads(destination.read_text()), report)
        destination.unlink()
        failed = self.run_channel("--report-output", str(destination), suite="WorkspaceWindowTests",
                                  output="PASS: incomplete fixture\n", expected=1)
        self.assertEqual(json.loads(destination.read_text()), failed)
        self.assertEqual(failed["status"], "failed")

    def test_explicit_report_refuses_existing_output_before_any_native_operation(self):
        destination = self.root / "existing-report.json"
        destination.write_text("previous result")
        absent_target = self.root / "must-not-create.json"
        dangling = self.root / "dangling-report.json"
        dangling.symlink_to(absent_target)
        for path in (destination, dangling):
            with self.subTest(path=path.name), contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as raised:
                self.run_channel("--report-output", str(path))
            self.assertEqual(raised.exception.code, 2)
        self.assertEqual(destination.read_text(), "previous result")
        self.assertTrue(dangling.is_symlink())
        self.assertFalse(absent_target.exists())
        self.assertEqual(self.commands, [])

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

    def test_explicit_fixture_root_is_forwarded_and_default_wrapper_cache_is_separate(self):
        path = self.root / "isolated"
        source = "import Foundation\nlet root = FileManager.default.temporaryDirectory\n"
        with mock.patch.object(run_qa, "FIXTURE_ROOT_PARENT", self.root):
            adapted = self.run_channel("--fixture-root", str(path), fixture_source=source,
                output=run_qa.FIXTURE_ROOT_MARKER + str(path) + "\n"
                    + run_qa.FIXTURE_CANONICAL_ROOT_MARKER + str(path) + "\nPASS: fictional adapter plumbing\n")
        suite = next(value for value in adapted["suites"] if value["name"] == "SoftwareUpdateTests")
        self.assertTrue(suite["fixtureAdapter"]["actualRootVerified"])
        self.assertEqual(suite["fixtureAdapter"]["replacementCount"], 1)
        native = [(command, environment) for command, environment in self.environments
                  if command[0].endswith("/SoftwareUpdateTests")]
        self.assertEqual(native[0][1][run_qa.FIXTURE_ROOT_ENV], str(path))
        default = self.run_channel(fixture_source=source)
        native = [(command, environment) for command, environment in self.environments
                  if command[0].endswith("/SoftwareUpdateTests")]
        self.assertNotEqual(native[0][0][0], native[1][0][0])
        self.assertIsNone(native[1][1])
        self.assertIsNone(default["fixtureRoot"])
        self.assertEqual((self.root / "Tests/SoftwareUpdateTests.swift").read_text(), source)
        self.assertEqual(self.source.read_text(), "struct Fixture {}\n")
        self.assertEqual(sum("-emit-library" in command for command in self.commands), 1,
                         "Runtime root adaptation must not produce a different production module")

    def test_success_without_using_requested_fixture_root_is_rejected(self):
        with mock.patch.object(run_qa, "FIXTURE_ROOT_PARENT", self.root):
            report = self.run_channel("--fixture-root", str(self.root / "unused"),
                fixture_source="let root = files.temporaryDirectory\n", expected=1)
        suite = next(value for value in report["suites"] if value["name"] == "SoftwareUpdateTests")
        self.assertEqual(suite["status"], "fixture_root_unverified")
        self.assertEqual(report["status"], "failed")

    def test_existing_fixture_root_is_rejected_before_any_native_operation(self):
        path = self.root / "existing"; path.mkdir()
        sentinel = path / "keep.txt"; sentinel.write_text("Existing fictional data")
        with mock.patch.object(run_qa, "FIXTURE_ROOT_PARENT", self.root), \
             contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as raised:
            self.run_channel("--fixture-root", str(path))
        self.assertEqual(raised.exception.code, 2)
        self.assertEqual(self.commands, [])
        self.assertEqual(sentinel.read_text(), "Existing fictional data")

    def test_launch_services_gets_explicit_fixture_root_and_uses_owned_bundle_staging(self):
        path = self.root / "isolated"
        name = "SearchWindowTests"
        output = (run_qa.FIXTURE_ROOT_MARKER + str(path) + "\n"
                  + run_qa.FIXTURE_CANONICAL_ROOT_MARKER + str(path) + "\nPASS: fictional adapter bridge\n")
        with mock.patch.object(run_qa, "FIXTURE_ROOT_PARENT", self.root):
            report = self.run_channel("--fixture-root", str(path), suite=name,
                fixture_source="let root = files.temporaryDirectory\n", output=output,
                receipt={"passed": True, "checks": 7})
        self.assertEqual(self.bundle_launches[0]["environment"][run_qa.FIXTURE_ROOT_ENV], str(path))
        command = next(command for command in self.commands if command[0] == "/usr/bin/open")
        self.assertTrue(Path(command[-1]).is_relative_to(path))
        suite = next(value for value in report["suites"] if value["name"] == name)
        self.assertTrue(suite["fixtureAdapter"]["actualRootVerified"])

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

    def test_preview_ownership_bundle_reports_success_only_after_native_completion(self):
        name = "PreviewZoomOwnershipTests"
        receipt = {"passed": True, "checks": 157, "suite": name, "pid": 4321}
        report = self.run_channel(suite=name, output=run_qa.NATIVE_COMPLETION_MARKERS[name] + "\n",
                                  receipt=receipt)
        suite = next(s for s in report["suites"] if s["name"] == name)
        self.assertEqual(suite["launchMethod"], "temporary_app_bundle")
        self.assertEqual(suite["completion"], receipt)
        self.assertTrue(suite["completionVerified"])
        self.assertEqual(report["status"], "passed")
        self.assertEqual(report["passedSuites"], 1)
        launches = [command for command in self.commands if command[0] != "xcrun"]
        self.assertEqual(len(launches), 1, "The native suite must have one owned bundle launch")
        self.assertEqual(launches[0][:3], ["/usr/bin/open", "-n", "-W"])
        self.assertEqual(len(self.bundle_launches), 1)
        bundle = self.bundle_launches[0]
        self.assertEqual(bundle["name"], "DaBin Preview Ownership QA.app")
        self.assertEqual(bundle["info"]["NSPrincipalClass"], "DaBinPreviewOwnershipApplication")
        self.assertEqual(bundle["info"]["CFBundleIdentifier"], "com.dabin.qa.previewownershipwindow")
        self.assertEqual(bundle["binary"], b"synthetic compile output")
        self.assertEqual(bundle["libraries"], {"libDaBinTestCore.dylib": b"synthetic compile output"})
        evidence = Path(bundle["environment"]["DABIN_PREVIEW_OWNERSHIP_QA_OUTPUT"])
        self.assertEqual(evidence.parent, Path(launches[0][-1]).parent,
                         "Runtime evidence belongs to this owned temporary fixture")

    def test_preview_bundle_success_exit_and_marker_cannot_replace_a_valid_receipt(self):
        name = "PreviewZoomOwnershipTests"
        valid = {"passed": True, "checks": 157, "suite": name, "pid": 4321}
        invalid = {
            "missing": None,
            "malformed JSON": "{unfinished",
            "non-object": [],
            "wrong suite": {**valid, "suite": "WorkspaceInputTests"},
            "missing suite": {key: value for key, value in valid.items() if key != "suite"},
            "missing PID": {key: value for key, value in valid.items() if key != "pid"},
            "zero PID": {**valid, "pid": 0},
            "negative PID": {**valid, "pid": -1},
            "boolean PID": {**valid, "pid": True},
            "string PID": {**valid, "pid": "4321"},
            "unfinished": {**valid, "passed": False},
            "no checks": {**valid, "checks": 0},
        }
        for label, receipt in invalid.items():
            with self.subTest(receipt=label):
                report = self.run_channel(suite=name, output=run_qa.NATIVE_COMPLETION_MARKERS[name] + "\n",
                                          receipt=receipt, expected=1)
                suite = next(s for s in report["suites"] if s["name"] == name)
                self.assertEqual(suite["launchMethod"], "temporary_app_bundle")
                self.assertTrue(suite["completionVerified"], "The native log alone must not certify completion")
                self.assertEqual(suite["status"], "failed")
                self.assertEqual(suite["exitCode"], 1)
                self.assertEqual(report["status"], "failed")
                self.assertEqual(report["passedSuites"], 0)
                self.assertEqual(report["failedSuites"], 1)

    def test_preview_bundle_valid_receipt_still_requires_full_cleanup_marker(self):
        name = "PreviewZoomOwnershipTests"
        receipt = {"passed": True, "checks": 157, "suite": name, "pid": 4321}
        report = self.run_channel(suite=name, output="PASS: first fixture only\n", receipt=receipt, expected=1)
        suite = next(s for s in report["suites"] if s["name"] == name)
        self.assertEqual(suite["completion"], receipt)
        self.assertEqual(suite["status"], "missing_completion")
        self.assertFalse(suite["completionVerified"])
        self.assertEqual(report["status"], "failed")

    def test_project_selector_bundle_rejects_partial_or_unowned_success_receipts(self):
        name = "ProjectSelectionKeyboardTests"
        marker = run_qa.NATIVE_COMPLETION_MARKERS[name] + "\n"
        complete = {"passed": True, "checks": 62, "suite": name, "pid": 4321}
        valid = self.run_channel(suite=name, output=marker, receipt=complete)
        suite = next(value for value in valid["suites"] if value["name"] == name)
        self.assertEqual(suite["launchMethod"], "temporary_app_bundle")
        self.assertTrue(suite["requiresWindowFocus"])
        # All native tools are mocked: this checks admission of this new
        # Launch Services flow, not the contents of a static registration list.
        for incomplete in ({**complete, "checks": 4}, {**complete, "checks": 50}, {**complete, "checks": 51}, {**complete, "checks": 52}, {**complete, "checks": 61}, {**complete, "suite": "AnotherFixture"},
                           {**complete, "pid": True}):
            with self.subTest(receipt=incomplete):
                failed = self.run_channel(suite=name, output=marker, receipt=incomplete, expected=1)
                result = next(value for value in failed["suites"] if value["name"] == name)
                self.assertEqual(result["status"], "failed")
                self.assertEqual(result["completion"], incomplete)
        missing_cleanup = self.run_channel(suite=name, output="PASS: early fixture only\n", receipt=complete, expected=1)
        result = next(value for value in missing_cleanup["suites"] if value["name"] == name)
        self.assertEqual(result["status"], "missing_completion")

    def test_project_manager_launches_in_its_own_app_and_verifies_its_receipt(self):
        name = "ProjectManagementInteractionTests"
        output = run_qa.NATIVE_COMPLETION_MARKERS[name] + "\n"
        receipt = {"passed": True, "suite": name, "pid": 4711, "checks": 320}
        report = self.run_channel(suite=name, output=output, receipt=receipt)
        result = next(s for s in report["suites"] if s["name"] == name)
        self.assertEqual(result["status"], "passed")
        self.assertEqual(result["launchMethod"], "temporary_app_bundle")
        self.assertIn("DABIN_PROJECT_MANAGEMENT_QA_OUTPUT", self.bundle_launches[-1]["environment"])
        failed = self.run_channel(suite=name, output=output, receipt={**receipt, "suite": "SearchWindowTests"}, expected=1)
        self.assertEqual(failed["failedSuites"], 1)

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
