"""Owned source-text fixtures for architecture contracts; no native launch."""
import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

from check_architecture import check_sources
from swift_source_scan import SwiftSourceError, code_only, declaration_body
import run_qa


def fixture():
    return {
        "Sources/DaBin/NavigationHistory.swift": "import Foundation\nstruct NavigationReconciliation { func resolve() {} }",
        "Sources/DaBin/TaskPlanning.swift": "import Foundation\nenum TaskPlanningPolicy { func plan() {} }",
        "Sources/DaBin/CaptureSnapshotPayload.swift": "import Foundation\nenum CaptureSnapshotPayload { func encoded(_ value: CaptureSnapshot) {} }",
        "Sources/DaBin/AIWorkConnection.swift": "import Foundation\nstruct AIWorkConnection {}\nstruct AIWorkProjectSelection {}",
        "Sources/DaBin/CodexChatReview.swift": "import Foundation\nstruct CodexChatReview {}",
        "Sources/DaBin/VoiceTranscriptionTypes.swift": "import Foundation\nstruct VoiceHelperRequest: Codable { let command: String }",
    }


class SwiftLexicalTests(unittest.TestCase):
    def test_meeting_context_cannot_add_network_or_legacy_cloud_speech(self):
        for token in ["URLSession", "URLRequest", "NWConnection", "Process", "WKWebView", "SFSpeechRecognizer"]:
            sources = fixture()
            sources["Sources/DaBin/MeetingContext.swift"] = "import Foundation\nlet leak = " + token + "()"
            self.assertTrue(any(item["rule"] == "meeting.local-only" for item in check_sources(sources)), token)
        sources = fixture()
        sources["Sources/DaBin/MeetingContext.swift"] = 'import Foundation\nlet text = "URLSession is not used"'
        self.assertEqual(check_sources(sources), [])

    def test_comments_and_strings_keep_locations_without_hiding_interpolation(self):
        source = '/* outer /* CaptureStore() */ end */\nlet text = "CaptureStore() \\(Task.run())"\n'
        scanned = code_only(source)
        self.assertEqual(len(scanned), len(source))
        self.assertEqual([i for i, c in enumerate(scanned) if c == "\n"],
                         [i for i, c in enumerate(source) if c == "\n"])
        self.assertNotIn("CaptureStore", scanned)
        self.assertIn("Task.run()", scanned)

    def test_raw_multiline_nested_interpolations_remain_executable_code(self):
        source = '#""" literal CaptureStore() \\#(f("x \\(try CaptureStore())")) """#'
        scanned = code_only(source)
        self.assertEqual(scanned.count("CaptureStore"), 1)
        self.assertIn("try CaptureStore()", scanned)

    def test_literal_braces_do_not_end_a_type(self):
        source = 'struct Policy { let text = "} {"; /* } */ func a() { } }'
        body, _ = declaration_body(code_only(source), "Policy")
        self.assertIn("func a()", body)

    def test_malformed_source_and_missing_duplicate_types_fail_closed(self):
        for source in ['"unterminated', '/* unterminated', '"a \\(call()']:
            with self.subTest(source=source), self.assertRaises(SwiftSourceError):
                code_only(source)
        for source in ["struct Other {}", "struct Policy {} struct Policy {}", "struct Policy {"]:
            with self.subTest(source=source), self.assertRaises(SwiftSourceError):
                declaration_body(code_only(source), "Policy")


class ArchitectureTests(unittest.TestCase):
    def test_current_minimal_boundaries_and_injected_storage_are_accepted(self):
        sources = fixture()
        sources["Sources/DaBin/FeatureView.swift"] = "struct FeatureView { let store: CaptureStore }"
        sources["Sources/DaBin/ApplicationCoordinator.swift"] = "let store = try CaptureStore()"
        self.assertEqual(check_sources(sources), [])

    def test_each_policy_rejects_real_effect_owner_dependency(self):
        cases = [("NavigationHistory.swift", "NavigationReconciliation", "CaptureStore"),
                 ("TaskPlanning.swift", "TaskPlanningPolicy", "CaptureRepository"),
                 ("CaptureSnapshotPayload.swift", "CaptureSnapshotPayload", "Capture"),
                 ("AIWorkConnection.swift", "AIWorkConnection", "UserDefaults"),
                 ("AIWorkConnection.swift", "AIWorkProjectSelection", "CaptureStore"),
                 ("CodexChatReview.swift", "CodexChatReview", "AIWorkSyncController")]
        for filename, name, forbidden in cases:
            sources = fixture()
            path = "Sources/DaBin/" + filename
            opening = f"{name} {{"
            sources[path] = sources[path].replace(opening, opening + f"\nlet owner: {forbidden}\n", 1)
            with self.subTest(name=name):
                self.assertTrue(any(forbidden in x["message"] for x in check_sources(sources)))

    def test_policy_extensions_in_other_files_share_the_same_contract(self):
        sources = fixture()
        sources["Sources/DaBin/Unrelated.swift"] = "extension NavigationReconciliation { var owner: AppState { fatalError() } }"
        findings = check_sources(sources)
        self.assertTrue(any(x["rule"] == "navigation.snapshot" and x["path"].endswith("Unrelated.swift") for x in findings))

    def test_new_session_and_voice_owners_cannot_leak_into_rules(self):
        for owner in ["ApplicationSessionEvents", "VoiceSessionTermination", "TaskFocusCoordinator",
                      "VoiceRecordingCoordinator", "VoiceTranscriptionService", "AIWorkSyncController"]:
            sources = fixture()
            sources["Sources/DaBin/TaskPlanning.swift"] = f"enum TaskPlanningPolicy {{ let owner: {owner} }}"
            with self.subTest(owner=owner):
                self.assertTrue(any(x["rule"] == "task.planning" and owner in x["message"] for x in check_sources(sources)))

    def test_capture_is_only_allowed_at_the_explicit_task_rule_boundary(self):
        sources = fixture()
        sources["Sources/DaBin/TaskPlanning.swift"] = "enum TaskPlanningPolicy { @MainActor static func plan(_ capture: Capture) {} }"
        self.assertEqual(check_sources(sources), [])
        sources["Sources/DaBin/NavigationHistory.swift"] = "struct NavigationReconciliation { let capture: Capture }"
        self.assertTrue(any(x["rule"] == "navigation.snapshot" for x in check_sources(sources)))

    def test_pure_collection_appending_is_allowed_but_foundation_file_io_is_not(self):
        sources = fixture()
        sources["Sources/DaBin/CaptureSnapshotPayload.swift"] = "enum CaptureSnapshotPayload { func join() { var a = [1]; a.append(contentsOf: [2]) } }"
        self.assertEqual(check_sources(sources), [])
        for call in ["Data(contentsOf: url)", "String.init(contentsOfFile: path)", "bytes.write(to: url)",
                     "text.write(toFile: path, atomically: true, encoding: .utf8)"]:
            sources["Sources/DaBin/CaptureSnapshotPayload.swift"] = f"enum CaptureSnapshotPayload {{ func run() {{ _ = {call} }} }}"
            with self.subTest(call=call):
                self.assertTrue(any(x["rule"] == "capture.payload" and "file I/O" in x["message"] for x in check_sources(sources)))

    def test_strings_and_comments_are_not_dependency_violations(self):
        sources = fixture()
        sources["Sources/DaBin/NavigationHistory.swift"] = '''
            import Foundation
            // struct NavigationReconciliation { let store: CaptureStore }
            struct NavigationReconciliation {
                let message = "CaptureStore AppState Task { }"
                /* nested /* CaptureStore() */ comment */
            }
        '''
        self.assertEqual(check_sources(sources), [])

    def test_storage_construction_in_interpolation_is_not_hidden(self):
        sources = fixture()
        sources["Sources/DaBin/FeatureView.swift"] = 'let message = "\\(try CaptureStore())"'
        self.assertTrue(any(x["rule"] == "storage.construction" for x in check_sources(sources)))

    def test_storage_init_spelling_and_source_location_are_checked(self):
        sources = fixture()
        sources["Sources/DaBin/FeatureView.swift"] = "\n\nlet store = try CaptureStore.init()"
        finding = next(x for x in check_sources(sources) if x["rule"] == "storage.construction")
        self.assertEqual(finding["line"], 3)

    def test_missing_policy_and_duplicate_declaration_are_failures(self):
        sources = fixture()
        del sources["Sources/DaBin/TaskPlanning.swift"]
        self.assertTrue(any(x["rule"] == "task.planning" for x in check_sources(sources)))
        sources = fixture()
        sources["Sources/DaBin/NavigationHistory.swift"] += "\nstruct NavigationReconciliation {}"
        self.assertTrue(any(x["rule"] == "navigation.snapshot" for x in check_sources(sources)))

    def test_attributed_and_scoped_imports_cannot_bypass_policy_or_helper_boundary(self):
        for statement in ["@preconcurrency import FluidAudio", "import class FluidAudio.Engine"]:
            sources = fixture()
            sources["Sources/DaBin/FeatureView.swift"] = statement
            with self.subTest(statement=statement):
                self.assertTrue(any(x["rule"] == "voice.helper" for x in check_sources(sources)))
        sources = fixture()
        sources["Sources/DaBin/TaskPlanning.swift"] = "@preconcurrency import AppKit\nenum TaskPlanningPolicy {}"
        self.assertTrue(any(x["rule"] == "task.planning" for x in check_sources(sources)))

    def test_wire_format_cannot_grow_app_or_inference_dependencies(self):
        for extra in ["import SwiftUI", "let owner: CaptureStore", "func run() { Task {} }"]:
            sources = fixture()
            sources["Sources/DaBin/VoiceTranscriptionTypes.swift"] += "\n" + extra
            with self.subTest(extra=extra):
                self.assertTrue(any(x["rule"] == "voice.protocol" for x in check_sources(sources)))


class NativeRunnerArchitectureGateTests(unittest.TestCase):
    def test_bad_boundary_blocks_the_native_runner_before_any_compiler_operation(self):
        with tempfile.TemporaryDirectory(prefix="DaBinArchitectureRunner-") as temporary:
            root = Path(temporary)
            data = fixture()
            data["Sources/DaBin/FeatureView.swift"] = "let store = try CaptureStore()"
            for name in ["scripts/run_qa.py", "scripts/test.sh", "scripts/project_inventory.py",
                         "scripts/check_architecture.py", "scripts/swift_source_scan.py"]:
                data[name] = "synthetic driver " + name
            for name, source in data.items():
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(source)
            report_path = root / "result.json"
            old_cwd = Path.cwd()
            try:
                with patch.object(run_qa, "ROOT", root), \
                     patch.object(run_qa, "sources", side_effect=lambda *_: sorted((root / "Sources/DaBin").glob("*.swift"))), \
                     patch.object(run_qa, "resources", return_value=[]), \
                     patch.object(run_qa, "decoder_inputs", return_value=[]), \
                     patch.object(run_qa, "hashes", side_effect=lambda paths: {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}), \
                     patch.object(run_qa, "capture", return_value="fixture toolchain"), \
                     patch.object(run_qa, "operation") as compiler, \
                     patch.object(sys, "argv", ["run_qa.py", "--only", "TaskPlanningTests", "--report-output", str(report_path)]), \
                     contextlib.redirect_stdout(io.StringIO()):
                    result = run_qa.main()
                compiler.assert_not_called()
            finally:
                os.chdir(old_cwd)
            report = json.loads(report_path.read_text())
            self.assertEqual(result, 1)
            self.assertEqual(report["status"], "failed")
            self.assertEqual(report["architectureGuard"]["status"], "failed")
            self.assertEqual(report["productionModule"]["status"], "blocked_by_architecture_failure")
            self.assertTrue((root / report["architectureGuard"]["report"]).exists())
            suite = next(x for x in report["suites"] if x["name"] == "TaskPlanningTests")
            self.assertEqual(suite["status"], "blocked_by_architecture_failure")


if __name__ == "__main__":
    unittest.main()
