"""Offline controls for explicit owned QA roots, wrapper identity and receipts.

No compiler, native app, personal archive, Launch Services or system pasteboard
is used. Files are small synthetic fixtures owned by this test invocation.
"""
import json
import os
from pathlib import Path
import stat
import tempfile
import unittest
from unittest import mock

import run_qa


class FixtureRootTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="DaBinQAFixtureControl-", dir="/private/tmp")
        self.addCleanup(self.temporary.cleanup)
        self.parent = Path(self.temporary.name)
        self.patcher = mock.patch.object(run_qa, "FIXTURE_ROOT_PARENT", self.parent)
        self.patcher.start(); self.addCleanup(self.patcher.stop)

    def test_new_root_is_private_owned_and_identity_verified(self):
        root = run_qa.create_fixture_root(self.parent / "new")
        self.assertEqual(root["uid"], os.geteuid())
        self.assertEqual(root["mode"], 0o700)
        self.assertTrue(root["createdByRunner"])
        run_qa.verify_fixture_root(root)
        self.assertEqual(Path(root["path"]).stat().st_ino, root["inode"])

    def test_physical_guard_does_not_compare_foundation_directory_aliases(self):
        root = run_qa.create_fixture_root(self.parent / "new")
        # Foundation can spell a valid /private/tmp root as /tmp when resolving
        # URLs. That display alias must not decide physical leaf authorization.
        with mock.patch.object(Path, "resolve", return_value=Path("/tmp/foundation-alias")):
            run_qa.verify_fixture_root(root)
            wrapper, _ = run_qa.test_wrapper("let root = files.temporaryDirectory\n", root)
        self.assertIn("Darwin.lstat($0, &details)", wrapper)
        self.assertIn("details.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)", wrapper)
        self.assertIn("details.st_uid == geteuid()", wrapper)
        self.assertIn("details.st_mode & 0o777 == 0o700", wrapper)
        self.assertIn('let prefix = "/private/tmp/"', wrapper)
        self.assertIn('!leaf.contains("/")', wrapper)
        self.assertIn("root.path == path", wrapper)
        self.assertIn("standardizedPath.withCString({ Darwin.lstat($0, &standardizedDetails) }) == 0", wrapper)
        self.assertIn("details.st_dev == standardizedDetails.st_dev", wrapper)
        self.assertIn("details.st_ino == standardizedDetails.st_ino", wrapper)
        self.assertIn("return standardizedRoot", wrapper)
        self.assertIn("FileHandle.standardOutput.write", wrapper)
        self.assertNotIn("root.standardizedFileURL.path == path", wrapper)
        self.assertNotIn("resolvingSymlinksInPath", wrapper)

    def test_existing_directory_is_not_reused_or_changed(self):
        directory = self.parent / "existing"; directory.mkdir(mode=0o755)
        sentinel = directory / "keep"; sentinel.write_text("Fictional existing bytes")
        before = stat.S_IMODE(directory.stat().st_mode)
        with self.assertRaises(ValueError): run_qa.create_fixture_root(directory)
        self.assertEqual(sentinel.read_text(), "Fictional existing bytes")
        self.assertEqual(stat.S_IMODE(directory.stat().st_mode), before)

    def test_symlink_and_dangling_leaf_are_rejected_without_following(self):
        target = self.parent / "target"; target.mkdir()
        for name, destination in [("link", target), ("dangling", self.parent / "not-created")]:
            link = self.parent / name; link.symlink_to(destination)
            with self.subTest(name=name), self.assertRaises(ValueError): run_qa.create_fixture_root(link)
            self.assertTrue(link.is_symlink())
        self.assertFalse((self.parent / "not-created").exists())

    def test_parent_symlink_is_not_followed(self):
        alias = self.parent / "alias"; alias.symlink_to(self.parent)
        with mock.patch.object(run_qa, "FIXTURE_ROOT_PARENT", alias), self.assertRaises(OSError):
            run_qa.create_fixture_root(alias / "must-not-create")
        self.assertFalse((self.parent / "must-not-create").exists())

    def test_relative_nested_outside_and_traversal_paths_are_rejected(self):
        paths = [Path("relative"), self.parent / "nested" / "child",
                 self.parent.parent / "outside-not-created", self.parent / "a" / ".." / "traversal"]
        for path in paths:
            with self.subTest(path=str(path)), self.assertRaises(ValueError): run_qa.create_fixture_root(path)
        self.assertEqual(list(self.parent.iterdir()), [])

    def test_owner_mismatch_is_rejected(self):
        with mock.patch.object(run_qa.os, "geteuid", return_value=os.geteuid() + 1), self.assertRaises(ValueError):
            run_qa.create_fixture_root(self.parent / "different-owner")

    def test_changed_permissions_are_rejected_before_launch(self):
        root = run_qa.create_fixture_root(self.parent / "new")
        Path(root["path"]).chmod(0o755)
        with self.assertRaises(ValueError): run_qa.verify_fixture_root(root)

    def test_replaced_identity_and_symlink_are_rejected(self):
        root = run_qa.create_fixture_root(self.parent / "new")
        path = Path(root["path"]); path.rename(self.parent / "original")
        path.mkdir(mode=0o700)
        with self.assertRaises(ValueError): run_qa.verify_fixture_root(root)
        path.rmdir(); path.symlink_to(self.parent / "original")
        with self.assertRaises(ValueError): run_qa.verify_fixture_root(root)


class FixtureWrapperTests(unittest.TestCase):
    def test_imported_helper_preserves_swift_marker_newline_escapes(self):
        # Test the Python runtime value consumed by copied Swift wrappers.
        # A non-raw triple quote turns these into invalid multiline literals.
        helper = run_qa.FIXTURE_ROOT_SWIFT
        for expression in ("root.path", "standardizedPath"):
            self.assertIn(expression + r' + "\n"', helper)
            self.assertNotIn(expression + ' + "\n"', helper)
        source = "let root = files.temporaryDirectory\n"
        wrapper, _ = run_qa.test_wrapper(source, {"path": "/private/tmp/fictional"})
        self.assertIn(helper, wrapper)

    def receipt_root(self):
        temporary = tempfile.TemporaryDirectory(prefix="DaBinQAReceiptControl-", dir="/private/tmp")
        self.addCleanup(temporary.cleanup)
        path = Path(temporary.name)
        details = path.lstat()
        return {"path": str(path), "uid": os.geteuid(), "mode": 0o700,
                "device": details.st_dev, "inode": details.st_ino}

    @staticmethod
    def receipt_output(root, canonical=None):
        return (run_qa.FIXTURE_ROOT_MARKER + root["path"] + "\n"
                + run_qa.FIXTURE_CANONICAL_ROOT_MARKER + (canonical or root["path"]) + "\n")

    def test_only_real_known_expressions_are_adapted(self):
        source = '''let first = FileManager.default.temporaryDirectory
let second = files.temporaryDirectory.appendingPathComponent("Fictional")
// FileManager.default.temporaryDirectory
/* files.temporaryDirectory /* nested */ */
let text = "FileManager.default.temporaryDirectory and \\\"files.temporaryDirectory\\\""
let raw = #"files.temporaryDirectory"#
let multiline = """FileManager.default.temporaryDirectory"""
let other = object.files.temporaryDirectory
'''
        adapted, count = run_qa.rewrite_fixture_roots(source)
        self.assertEqual(count, 2)
        self.assertIn("let first = DaBinQAFixtureDirectory.url", adapted)
        self.assertIn('let second = DaBinQAFixtureDirectory.url.appendingPathComponent("Fictional")', adapted)
        self.assertEqual(adapted.split("//", 1)[1], source.split("//", 1)[1])

    def test_default_wrapper_is_exact_and_has_no_adapter(self):
        source = "import Foundation\nlet root = FileManager.default.temporaryDirectory\n"
        wrapper, identity = run_qa.test_wrapper(source)
        self.assertEqual(wrapper, "@testable import DaBinTestCore\n" + source)
        self.assertFalse(identity["enabled"])
        self.assertEqual(identity["replacementCount"], 0)

    def test_adapted_cache_cannot_reuse_default_or_changed_wrapper(self):
        source = "import Foundation\nlet root = files.temporaryDirectory\n"
        _, default = run_qa.test_wrapper(source)
        wrapper, adapted = run_qa.test_wrapper(source, {"path": "/private/tmp/fictional"})
        _, changed = run_qa.test_wrapper(source + "// Changed fixture\n", {"path": "/private/tmp/fictional"})
        names = {run_qa.test_cache_name("FixtureTests", "a" * 64, value) for value in [default, adapted, changed]}
        self.assertEqual(len(names), 3)
        self.assertEqual(adapted["replacementCount"], 1)
        self.assertEqual(len(adapted["adapterSHA256"]), 64)
        self.assertEqual(len(adapted["wrapperSHA256"]), 64)
        self.assertIn("DABIN_QA_FIXTURE_ROOT", wrapper)
        self.assertNotIn("/private/tmp/fictional", wrapper)

    def test_each_private_runtime_root_reuses_same_adapter_not_an_embedded_path(self):
        source = "let root = FileManager.default.temporaryDirectory\n"
        first = run_qa.test_wrapper(source, {"path": "/private/tmp/one"})
        second = run_qa.test_wrapper(source, {"path": "/private/tmp/two"})
        self.assertEqual(first, second)

    def test_runtime_receipt_is_required_for_a_passing_adapted_fixture(self):
        root = self.receipt_root()
        for output in ["PASS\n", run_qa.FIXTURE_ROOT_MARKER + "/private/tmp/different\n",
                       run_qa.FIXTURE_ROOT_MARKER + root["path"] + "\n",
                       self.receipt_output(root) + run_qa.FIXTURE_CANONICAL_ROOT_MARKER + root["path"] + "\n"]:
            suite = {"status": "passed", "fixtureAdapter": {"replacementCount": 1}}
            run_qa.verify_fixture_receipt(suite, output, root)
            self.assertEqual(suite["status"], "fixture_root_unverified")
            self.assertFalse(suite["fixtureAdapter"]["actualRootVerified"])
        suite = {"status": "passed", "fixtureAdapter": {"replacementCount": 1}}
        run_qa.verify_fixture_receipt(suite, self.receipt_output(root), root)
        self.assertEqual(suite["status"], "passed")
        self.assertEqual(suite["fixtureAdapter"]["actualRoot"], root["path"])

    def test_canonical_alias_receipt_proves_same_physical_directory(self):
        root = self.receipt_root()
        canonical = str(Path("/tmp") / Path(root["path"]).name)
        suite = {"status": "passed", "fixtureAdapter": {"replacementCount": 1}}
        run_qa.verify_fixture_receipt(suite, self.receipt_output(root, canonical), root)
        self.assertEqual(suite["status"], "passed")
        self.assertEqual(suite["fixtureAdapter"]["configuredRoot"], root["path"])
        self.assertEqual(suite["fixtureAdapter"]["actualRoot"], canonical)
        self.assertTrue(suite["fixtureAdapter"]["actualRootVerified"])

    def test_other_directory_or_replaced_identity_cannot_supply_canonical_receipt(self):
        root = self.receipt_root()
        other = self.receipt_root()
        for canonical in [other["path"], str(Path(root["path"]) / ".." / Path(root["path"]).name)]:
            suite = {"status": "passed", "fixtureAdapter": {"replacementCount": 1}}
            run_qa.verify_fixture_receipt(suite, self.receipt_output(root, canonical), root)
            self.assertEqual(suite["status"], "fixture_root_unverified")
        changed = {**root, "inode": root["inode"] + 1}
        suite = {"status": "passed", "fixtureAdapter": {"replacementCount": 1}}
        run_qa.verify_fixture_receipt(suite, self.receipt_output(changed), changed)
        self.assertEqual(suite["status"], "fixture_root_unverified")

    def test_proven_root_is_retained_when_product_assertions_fail(self):
        root = self.receipt_root()
        suite = {"status": "failed", "fixtureAdapter": {"replacementCount": 1}}
        run_qa.verify_fixture_receipt(suite, self.receipt_output(root) + "Failed assertion\n", root)
        self.assertEqual(suite["status"], "failed")
        self.assertTrue(suite["fixtureAdapter"]["actualRootVerified"])

    def test_suites_without_temp_expressions_do_not_claim_a_runtime_root(self):
        suite = {"status": "passed", "fixtureAdapter": {"replacementCount": 0}}
        run_qa.verify_fixture_receipt(suite, "PASS\n", {"path": "/private/tmp/fictional"})
        self.assertEqual(suite["fixtureAdapter"]["runtimeVerification"], "not_required")
        self.assertNotIn("actualRootVerified", suite["fixtureAdapter"])


class ReportedSummaryTests(unittest.TestCase):
    def test_extended_media_final_pass_wins_over_negative_case_name(self):
        final = "Extended media interaction QA passed (245 checks); renders: /private/tmp/dabin-extended-media-qa"
        output = ("Extended media QA: failed local video\nExtended media QA: Quick Look\n"
                  + final + "\nCOMPLETE: ExtendedMediaInteractionTests finished every fixture and cleanup\n")
        self.assertEqual(run_qa.reported_summary(output, "passed"), final)

    def test_preview_reading_profile_is_a_summary_only_after_status_passes(self):
        profile = "Preview reading profile: 225 checks, 30 inputs, 15 private-board arrivals; input p95 33.132 ms, zoom runloop p95 29.451 ms; report: /private/tmp/fictional"
        output = profile + "\nCOMPLETE: PreviewReadingPerformanceTests finished every fixture and cleanup\n"
        self.assertEqual(run_qa.reported_summary(output, "passed"), profile)
        for status in ["failed", "timed_out", "native_completion_unverified"]:
            with self.subTest(status=status):
                self.assertEqual(run_qa.reported_summary(output, status), "")

    def test_actual_failure_overrides_earlier_passing_progress(self):
        failure = 'Preview reading performance QA failed: Error Domain=PreviewReadingPerformance Code=18 "Runloop budget exceeded"'
        output = "PASS: 5 setup checks\n" + failure + "\nCleanup finished\n"
        self.assertEqual(run_qa.reported_summary(output, "failed"), failure)

    def test_native_fail_marker_and_suite_named_failure_are_retained(self):
        for failure in ["FAIL: Rich note input: missing control", "HeaderInteractionTests failed: unavailable native target"]:
            with self.subTest(failure=failure):
                self.assertEqual(run_qa.reported_summary("Setup\n" + failure + "\n", "failed"), failure)

    def test_passing_syntax_handles_existing_noncolon_and_qa_formats(self):
        for final in ["PASS 372 robot window transition checks", "PASS NavigationGestureTests 40 checks; native input",
                      "Card deletion interaction QA passed 25 checks.", "Timeline calendar 62 checks passed"]:
            with self.subTest(final=final):
                self.assertEqual(run_qa.reported_summary(final + "\nCOMPLETE: cleanup\n", "passed"), final)

    def test_progress_and_framework_warning_are_not_result_summaries(self):
        output = "Extended media QA: failed local video\n2026-11-03 system sandbox_extension_consume failed\n"
        self.assertEqual(run_qa.reported_summary(output, "passed"), "")
        self.assertEqual(run_qa.reported_summary(output, "failed"), "")

    def test_failure_word_inside_passing_description_does_not_reclassify_it(self):
        final = "PASS: 80 outgoing snapshot checks; failed-publication and recovery covered"
        self.assertEqual(run_qa.reported_summary(final, "passed"), final)
        self.assertEqual(run_qa.reported_summary(final, "failed"), "")

    def test_latest_explicit_success_is_reported_without_completion_marker(self):
        # This helper does not qualify completion. The unchanged caller has
        # already checked the process result and required native receipt.
        self.assertEqual(run_qa.reported_summary("PASS: 2 setup checks\nPASS: 4 final checks", "passed"),
                         "PASS: 4 final checks")


class ReportCheckpointTests(unittest.TestCase):
    def test_partial_checkpoint_retains_pending_scope_and_cannot_be_pass(self):
        with tempfile.TemporaryDirectory(prefix="DaBinQACheckpointControl-", dir="/private/tmp") as directory:
            root = Path(directory); run = root / "build/qa/runs/current"; run.mkdir(parents=True)
            output = root / "requested.json"
            report = {"status": "running", "distribution": "app-store",
                      "requestedSuiteNames": ["Done", "Failed", "Pending"],
                      "suites": [{"name": "Done", "status": "passed"}, {"name": "Failed", "status": "failed"}]}
            with mock.patch.object(run_qa, "ROOT", root):
                run_qa.checkpoint_report(report, run, output, initial=True)
                saved = json.loads(output.read_text())
                self.assertEqual(saved["status"], "running")
                self.assertEqual(saved["passedSuites"], 1)
                self.assertEqual(saved["failedSuites"], 1)
                self.assertEqual(saved["pendingSuiteNames"], ["Pending"])
                self.assertEqual(json.loads((run / "report.json").read_text()), saved)
                report["status"] = "interrupted"
                run_qa.checkpoint_report(report, run, output)
                self.assertEqual(json.loads(output.read_text())["status"], "interrupted")
                self.assertFalse(list(root.rglob(".qa-report-*")))

    def test_initial_external_report_refuses_an_existing_result(self):
        with tempfile.TemporaryDirectory(prefix="DaBinQACheckpointControl-", dir="/private/tmp") as directory:
            root = Path(directory); output = root / "keep.json"; output.write_text("Existing evidence")
            report = {"status": "running", "distribution": "direct", "requestedSuiteNames": [], "suites": []}
            with mock.patch.object(run_qa, "ROOT", root), self.assertRaises(FileExistsError):
                run_qa.checkpoint_report(report, root, output, initial=True)
            self.assertEqual(output.read_text(), "Existing evidence")


if __name__ == "__main__": unittest.main()
