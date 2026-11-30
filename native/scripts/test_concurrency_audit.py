"""Audit command/result contract tests. No real compiler or app is launched."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

import audit_concurrency as audit


class ConcurrencyAuditTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="DaBinConcurrencyTool-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        for name in ["Sources/DaBin/First.swift", "Sources/DaBin/DaBinMain.swift",
                     "ThirdParty/Zstandard/include/DaBinZstd/module.modulemap",
                     "scripts/audit_concurrency.py", "scripts/project_inventory.py", "scripts/run_qa.py",
                     "scripts/check_architecture.py", "scripts/swift_source_scan.py"]:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("synthetic " + name)
        for filename, source in {
            "NavigationHistory.swift": "struct NavigationReconciliation {}",
            "TaskPlanning.swift": "enum TaskPlanningPolicy {}",
            "CaptureSnapshotPayload.swift": "enum CaptureSnapshotPayload {}",
            "VoiceTranscriptionTypes.swift": "import Foundation\nstruct VoiceHelperRequest: Codable {}",
        }.items():
            (self.root / "Sources/DaBin" / filename).write_text(source)
        self.output = self.root / "audit-result"

    def test_plan_enables_complete_checking_and_promotes_all_warnings(self):
        command = audit.command(self.root, self.output, "direct", "Release")
        for flag in ["-strict-concurrency=complete", "-warn-concurrency", "-warnings-as-errors", "-typecheck"]:
            self.assertIn(flag, command)
        self.assertEqual(command[command.index("-swift-version") + 1], "5")
        self.assertIn("DABIN_DIRECT_UPDATES", command)
        self.assertIn(str(self.root / "Sources/DaBin/First.swift"), command)
        self.assertIn(str(self.root / "Sources/DaBin/DaBinMain.swift"), command)
        self.assertFalse(self.output.exists())

    def test_channel_definitions_follow_the_shared_native_runner(self):
        command = audit.command(self.root, self.output, "app-store", "Debug")
        self.assertIn("DEBUG", command)
        self.assertNotIn("DABIN_DIRECT_UPDATES", command)

    def test_real_input_inventory_binds_sources_headers_and_driver(self):
        before = audit.input_snapshot(self.root)
        self.assertIn("Sources/DaBin/DaBinMain.swift", before)
        for name in ["Sources/DaBin/First.swift", "Sources/DaBin/DaBinMain.swift", "scripts/run_qa.py",
                     "ThirdParty/Zstandard/include/DaBinZstd/module.modulemap"]:
            path = self.root / name
            original = path.read_text()
            path.write_text(original + " changed")
            with self.subTest(name=name):
                self.assertNotEqual(before[name], audit.input_snapshot(self.root)[name])
            path.write_text(original)

    def run_fake(self, process):
        with patch.object(audit, "capture", return_value="fixture toolchain"), \
             patch.object(audit.subprocess, "Popen", return_value=process):
            return audit.run(self.root, self.output, "direct", "Release", 30)

    def test_nonzero_compiler_result_is_not_waived_and_artifacts_survive(self):
        process = Mock()
        process.wait.return_value = 1
        report = self.run_fake(process)
        self.assertEqual(report["status"], "failed")
        self.assertTrue(report["warningsAreErrors"])
        self.assertEqual(report["warningExemptions"], [])
        self.assertTrue((self.output / "compiler.log").exists())
        self.assertEqual(json.loads((self.output / "report.json").read_text())["exitCode"], 1)

    def test_standard_diagnostic_headers_keep_locations_and_ignore_source_text(self):
        log = '''/private/tmp/Some File.swift:189:17: warning: capture of a non-Sendable value
<unknown>:0: error: non-Sendable key path
warning: a command-line warning
swift-frontend: error: typechecking failed
/private/tmp/Other.swift: warning: file-wide warning
  19 | let message = "warning: ordinary source text"
       ^ the source shows a warning: example
Explanatory prose with spaces: warning: not a diagnostic header
/private/tmp/Other.swift:12:3: note: a declaration note
'''
        values = audit.compiler_diagnostics(log)
        self.assertEqual([x["severity"] for x in values], ["warning", "error", "warning", "error", "warning"])
        self.assertEqual(values[0]["location"], "/private/tmp/Some File.swift")
        self.assertEqual((values[0]["sourceLine"], values[0]["sourceColumn"], values[0]["logLine"]), (189, 17, 1))
        self.assertEqual((values[1]["location"], values[1]["sourceLine"]), ("<unknown>", 0))
        self.assertIsNone(values[2]["location"])

    def test_zero_exit_with_warning_or_error_diagnostics_cannot_pass(self):
        for severity in ["warning", "error"]:
            with self.subTest(severity=severity):
                output = self.root / ("diagnostic-" + severity)
                process = Mock()
                def finish(**_):
                    (output / "compiler.log").write_text(f"/tmp/Feature.swift:7:12: {severity}: retained SDK diagnostic\n")
                    return 0
                process.wait.side_effect = finish
                with patch.object(audit, "capture", return_value="fixture toolchain"), \
                     patch.object(audit.subprocess, "Popen", return_value=process):
                    report = audit.run(self.root, output, "direct", "Release", 30)
                self.assertEqual(report["exitCode"], 0)
                self.assertEqual(report["status"], "failed_diagnostics")
                self.assertEqual(report["diagnosticCounts"][severity], 1)
                self.assertEqual(report["warningExemptions"], [])
                self.assertEqual(report["diagnostics"][0]["sourceLine"], 7)

    def test_success_requires_zero_warning_and_error_headers(self):
        process = Mock()
        process.wait.return_value = 0
        report = self.run_fake(process)
        self.assertEqual(report["status"], "passed")
        self.assertEqual(report["diagnosticCounts"], {"warning": 0, "error": 0})
        self.assertEqual(report["diagnostics"], [])

    def test_successful_compiler_cannot_certify_changed_source(self):
        process = Mock()
        def finish(**_):
            (self.root / "Sources/DaBin/First.swift").write_text("changed during compile")
            return 0
        process.wait.side_effect = finish
        report = self.run_fake(process)
        self.assertEqual(report["status"], "invalidated_by_source_changes")
        self.assertTrue(report["sourceChangedDuringRun"])
        self.assertEqual(report["compilerStatusBeforeInvalidation"], "passed")

    def test_timeout_uses_owned_native_runner_cleanup_and_preserves_result(self):
        process = Mock()
        process.wait.side_effect = subprocess.TimeoutExpired("fixture", 30)
        process.returncode = -9
        with patch.object(audit, "stop_owned_process_group", return_value={"leaderReaped": True}) as cleanup:
            report = self.run_fake(process)
        cleanup.assert_called_once_with(process)
        self.assertEqual(report["status"], "timed_out")
        self.assertTrue(report["timeoutCleanup"]["leaderReaped"])

    def test_missing_driver_input_cannot_be_certified_even_if_compiler_succeeds(self):
        (self.root / "scripts/run_qa.py").unlink()
        process = Mock()
        process.wait.return_value = 0
        report = self.run_fake(process)
        self.assertEqual(report["status"], "invalidated_by_unreadable_inputs")
        self.assertIn("scripts/run_qa.py", report["unreadableInputs"])

    def test_missing_toolchain_identity_cannot_be_certified(self):
        process = Mock()
        process.wait.return_value = 0
        with patch.object(audit, "capture", return_value={"error": "unavailable"}), \
             patch.object(audit.subprocess, "Popen", return_value=process):
            report = audit.run(self.root, self.output, "direct", "Release", 30)
        self.assertEqual(report["status"], "invalidated_by_toolchain_metadata")

    def test_existing_result_directory_is_never_overwritten(self):
        self.output.mkdir()
        sentinel = self.output / "report.json"
        sentinel.write_text("previous evidence")
        with self.assertRaises(FileExistsError):
            self.run_fake(Mock())
        self.assertEqual(sentinel.read_text(), "previous evidence")

    def test_architecture_failure_prevents_compiler_launch(self):
        (self.root / "Sources/DaBin/First.swift").write_text("let store = try CaptureStore()")
        with patch.object(audit, "capture", return_value="fixture toolchain"), \
             patch.object(audit.subprocess, "Popen") as launch:
            report = audit.run(self.root, self.output, "direct", "Release", 30)
        launch.assert_not_called()
        self.assertEqual(report["status"], "blocked_by_architecture_failure")
        self.assertEqual(report["architectureGuard"]["status"], "failed")
        self.assertTrue((self.output / "architecture.json").exists())


if __name__ == "__main__":
    unittest.main()
