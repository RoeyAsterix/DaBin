"""Local-build Search gate regressions; native launches and compilation are mocked."""
import contextlib
import copy
import hashlib
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import build_app


class SearchInputBuildGateTests(unittest.TestCase):
    def setUp(self):
        self.inputs = {"Sources/DaBin/Fictional.swift": "fixture", "Tests/SearchInputTests.swift": "fixture"}
        self.report = {
            "schemaVersion": 1, "status": "passed", "coverage": "selected_suites",
            "configuration": "Release", "distribution": "direct", "target": build_app.TARGET,
            "compileDefinitions": ["DABIN_DIRECT_UPDATES"], "sourceChangedDuringRun": False,
            "inputs": self.inputs, "sourceFingerprint": build_app.fingerprint(self.inputs),
            "passedSuites": 1, "failedSuites": 0, "productionModule": {"status": "passed"},
            "startedAtUTC": "2026-10-16T12:00:00+00:00", "finishedAtUTC": "2026-10-16T12:00:10+00:00",
            "suites": [{"name": "SearchInputTests", "status": "passed", "exitCode": 0,
                        "compile": {"status": "passed"}, "requiresWindowFocus": True,
                        "completionVerified": True},
                       {"name": "OtherTests", "status": "not_requested"}],
        }

    def invoke_gate(self, report=None, snapshots=None, failure=None, missing=False):
        commands = []
        payload = json.dumps(self.report if report is None else report).encode()

        def run(arguments):
            commands.append([str(value) for value in arguments])
            if failure:
                raise failure
            destination = Path(arguments[arguments.index("--report-output") + 1])
            self.assertFalse(destination.exists(), "Each build owns a fresh report destination")
            if not missing:
                destination.write_bytes(payload)

        with mock.patch.object(build_app, "input_snapshot", side_effect=snapshots or [self.inputs, self.inputs]), \
             mock.patch.object(build_app, "run", side_effect=run), \
             contextlib.redirect_stdout(io.StringIO()):
            result = build_app.run_search_input_gate(self.report["configuration"])
        return result, commands, payload

    def test_each_build_runs_native_input_again_and_binds_its_report(self):
        paths = []
        for configuration in ("Release", "Debug"):
            self.report["configuration"] = configuration
            self.report["compileDefinitions"] = build_app.compilation_conditions("direct", configuration)
            for _ in range(2):
                (inputs, receipt), commands, payload = self.invoke_gate()
                self.assertEqual(inputs, self.inputs)
                self.assertEqual(len(commands), 1)
                command = commands[0]
                self.assertEqual(command[:8], [sys.executable, str(build_app.ROOT / "scripts/run_qa.py"),
                                 "--only", "SearchInputTests", "--configuration", configuration,
                                 "--distribution", "direct"])
                paths.append(command[-1])
                self.assertEqual(receipt["sourceFingerprint"], build_app.fingerprint(self.inputs))
                self.assertEqual(receipt["reportSHA256"], hashlib.sha256(payload).hexdigest())
                self.assertTrue(receipt["completionVerified"])
                self.assertEqual(receipt["configuration"], configuration)
        self.assertEqual(len(set(paths)), 4, "No build may reuse a prior invocation's report")

    def test_runner_failure_or_missing_receipt_cannot_use_a_previous_pass(self):
        with self.assertRaises(subprocess.CalledProcessError):
            self.invoke_gate(failure=subprocess.CalledProcessError(1, "fictional runner"))
        with self.assertRaisesRegex(ValueError, "this invocation"):
            self.invoke_gate(missing=True)

    def test_changed_sources_after_native_completion_block_the_build(self):
        with self.assertRaisesRegex(ValueError, "inputs changed"):
            self.invoke_gate(snapshots=[self.inputs, {**self.inputs, "Sources/DaBin/Fictional.swift": "changed"}])

    def test_report_must_match_exact_sources_channel_configuration_and_completed_typing(self):
        changes = [
            ("status", "failed"), ("sourceChangedDuringRun", True), ("configuration", "Debug"),
            ("distribution", "app-store"), ("compileDefinitions", []), ("target", "wrong-target"),
            ("coverage", "full_registered_suite"), ("inputs", {"stale": "fixture"}),
            ("sourceFingerprint", "stale-fingerprint"), ("passedSuites", 0), ("failedSuites", 1),
            ("productionModule", {"status": "failed"}), ("suites", []),
        ]
        for key, value in changes:
            report = copy.deepcopy(self.report)
            report[key] = value
            with self.subTest(field=key), self.assertRaises(ValueError):
                build_app.validate_search_input_report(report, "Release", self.inputs)
        for key, value in (("name", "OtherTests"), ("status", "not_requested"),
                           ("exitCode", 1), ("exitCode", False), ("compile", {"status": "failed"}),
                           ("completionVerified", False), ("requiresWindowFocus", False)):
            report = copy.deepcopy(self.report)
            report["suites"][0][key] = value
            with self.subTest(suite_field=key, value=value), self.assertRaises(ValueError):
                build_app.validate_search_input_report(report, "Release", self.inputs)
        report = copy.deepcopy(self.report)
        report["suites"].append(copy.deepcopy(report["suites"][0]))
        with self.assertRaises(ValueError):
            build_app.validate_search_input_report(report, "Release", self.inputs)

    def test_failed_gate_stops_main_before_inventory_compilation_or_output_mutation(self):
        with tempfile.TemporaryDirectory(prefix="dabin-build-gate-test-") as temporary:
            root = Path(temporary)
            existing = root / "build/DaBin.app/preserved"
            existing.parent.mkdir(parents=True)
            existing.write_bytes(b"previous successful app")
            with mock.patch.object(build_app, "ROOT", root), \
                 mock.patch.object(build_app, "run_search_input_gate", side_effect=ValueError("typing failed")), \
                 mock.patch.object(build_app, "build_inventory") as inventory, \
                 mock.patch.object(build_app, "run") as command, \
                 mock.patch.object(build_app.os, "chdir"), \
                 mock.patch.object(sys, "argv", ["build_app.py"]):
                with self.assertRaisesRegex(ValueError, "typing failed"):
                    build_app.main()
            inventory.assert_not_called()
            command.assert_not_called()
            self.assertEqual(existing.read_bytes(), b"previous successful app")


if __name__ == "__main__":
    unittest.main()
