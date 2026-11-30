#!/usr/bin/env python3
"""Offline owned-fixture checks for QA dependency snapshot invalidation.

Only input_snapshot's AST is executed. No runner main, compiler, native test,
release helper, installed app or personal archive is imported or launched.
"""
import argparse
import ast
import hashlib
from pathlib import Path
import re
import tempfile
import unittest

from project_inventory import decoder_inputs

RUNNER = Path(__file__).with_name("run_qa.py")
UPDATE_TEST = Path(__file__).resolve().parents[1] / "Tests/UpdateConfigurationTests.swift"


def load_snapshot(path, root):
    tree = ast.parse(path.read_text())
    functions = [node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == "input_snapshot"]
    if len(functions) != 1:
        raise ValueError("Expected exactly one input_snapshot function")
    namespace = {
        "ROOT": root, "decoder_inputs": decoder_inputs,
        "hashlib": hashlib,
        "sources": lambda: sorted(root.glob("Sources/DaBin/*.swift")),
        "resources": lambda: [root / "Resources/PrivacyPolicy.md", root / "Resources/robot.svg"],
    }
    code = compile(ast.Module(body=functions, type_ignores=[]), str(path), "exec")
    exec(code, namespace)
    return namespace["input_snapshot"]


def consumed_paths(path):
    source = path.read_text()
    # The current suite's direct static file readers and executed helper. Any
    # added literal reader makes the coverage check demand a new snapshot key.
    readers = re.findall(r'text\("([^"]+)"\)', source)
    readers += re.findall(r'URL\(fileURLWithPath:\s*"([^"]+)"\)', source)
    readers += re.findall(r'let arguments = \["([^"]+)"', source)
    return set(readers)


class InputSnapshotTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="DaBinQAInputSnapshot-")
        self.addCleanup(self.temporary.cleanup)
        self.fixture = Path(self.temporary.name).resolve()
        self.root = self.fixture / "native"
        self.root.mkdir()
        self.dependencies = consumed_paths(UPDATE_TEST)
        self.assertTrue(self.dependencies)
        names = self.dependencies | {
            "Sources/DaBin/Fixture.swift", "Resources/robot.svg", "Resources/DaBin.entitlements",
            "scripts/run_qa.py", "scripts/test.sh", "scripts/project_inventory.py",
            "scripts/check_architecture.py", "scripts/swift_source_scan.py",
            "Tests/UpdateConfigurationTests.swift", "Tests/DomainTests.swift", "Tests/OtherTests.swift",
            "Handoff/implementation/search-cases.json",
        }
        for name in names:
            target = self.root / name
            # Swift source is read as data. Even if a future literal path is
            # malformed, this fixture must never write beyond its owned root.
            target.resolve().relative_to(self.fixture)
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(("synthetic input " + name).encode())
        self.snapshot = load_snapshot(RUNNER, self.root)

    def test_decoder_source_and_module_headers_invalidate_native_results(self):
        files = ["ThirdParty/Zstandard/zstddeclib.c", "ThirdParty/Zstandard/include/DaBinZstd/zstd.h",
                 "ThirdParty/Zstandard/include/DaBinZstd/zstd_errors.h", "ThirdParty/Zstandard/include/DaBinZstd/module.modulemap"]
        for name in files:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("first")
        snapshot = self.snapshot(["OtherTests"])
        for name in files:
            (self.root / name).write_text("changed")
            self.assertNotEqual(snapshot[name], self.snapshot(["OtherTests"])[name])

    def test_architecture_guard_drivers_bind_every_native_result(self):
        before = self.snapshot(["OtherTests"])
        for name in ["scripts/check_architecture.py", "scripts/swift_source_scan.py"]:
            path = self.root / name
            original = path.read_bytes()
            with self.subTest(path=name):
                self.assertEqual(before[name], hashlib.sha256(original).hexdigest())
                try:
                    path.write_bytes(original + b" changed contract")
                    after = self.snapshot(["OtherTests"])
                    self.assertNotEqual(before, after)
                    self.assertEqual({key for key in before if before[key] != after[key]}, {name})
                finally:
                    path.write_bytes(original)

    def test_all_consumed_update_inputs_are_content_hashed(self):
        snapshot = self.snapshot(["UpdateConfigurationTests"])
        for name in sorted(self.dependencies):
            with self.subTest(path=name):
                self.assertEqual(snapshot.get(name), hashlib.sha256((self.root / name).read_bytes()).hexdigest())

    def test_each_consumed_input_change_invalidates_snapshot(self):
        before = self.snapshot(["UpdateConfigurationTests"])
        for name in sorted(self.dependencies):
            path = self.root / name
            original = path.read_bytes()
            with self.subTest(path=name):
                try:
                    path.write_bytes(original + b"\nchanged after initial snapshot")
                    after = self.snapshot(["UpdateConfigurationTests"])
                    self.assertNotEqual(before, after)
                    self.assertEqual({key for key in before.keys() | after.keys() if before.get(key) != after.get(key)}, {name})
                finally:
                    path.write_bytes(original)

    def test_each_consumed_input_deletion_is_missing_and_invalidates(self):
        before = self.snapshot(["UpdateConfigurationTests"])
        for name in sorted(self.dependencies):
            path = self.root / name
            original = path.read_bytes()
            with self.subTest(path=name):
                try:
                    path.unlink()
                    after = self.snapshot(["UpdateConfigurationTests"])
                    self.assertNotEqual(before, after)
                    # Sources are inventoried by glob; explicit update inputs
                    # still retain a missing source key for this selected suite.
                    self.assertEqual(after.get(name), "MISSING")
                finally:
                    path.write_bytes(original)

    def test_newly_supplied_parent_input_invalidates_missing_snapshot(self):
        name = "../docs/RELEASING.md"
        path = self.root / name
        path.unlink()
        missing = self.snapshot(["UpdateConfigurationTests"])
        self.assertEqual(missing.get(name), "MISSING")
        path.write_text("newly supplied synthetic release guide")
        complete = self.snapshot(["UpdateConfigurationTests"])
        self.assertNotEqual(missing, complete)
        self.assertEqual(complete[name], hashlib.sha256(path.read_bytes()).hexdigest())

    def test_update_only_inputs_do_not_expand_unrelated_suite_scope(self):
        before = self.snapshot(["OtherTests"])
        update_only = self.dependencies - before.keys()
        self.assertTrue({"../README.md", "DaBin.xcodeproj/project.pbxproj", "scripts/stage_release_assets.py"} <= update_only)
        for name in update_only:
            path = self.root / name
            path.write_bytes(path.read_bytes() + b" unrelated selected-suite change")
        self.assertEqual(before, self.snapshot(["OtherTests"]))

    def test_domain_fixture_remains_selected_and_content_hashed(self):
        name = "Handoff/implementation/search-cases.json"
        domain = self.snapshot(["DomainTests"])
        other = self.snapshot(["OtherTests"])
        self.assertIn(name, domain)
        self.assertNotIn(name, other)
        path = self.root / name
        path.write_bytes(path.read_bytes() + b" changed fixture")
        self.assertNotEqual(domain, self.snapshot(["DomainTests"]))
        self.assertEqual(other, self.snapshot(["OtherTests"]))

    def test_existing_general_and_selected_test_inputs_still_invalidate(self):
        names = ["Sources/DaBin/Fixture.swift", "Resources/robot.svg", "Resources/Info.plist",
                 "Resources/DaBin.entitlements", "scripts/run_qa.py", "scripts/test.sh",
                 "scripts/project_inventory.py", "Tests/UpdateConfigurationTests.swift"]
        before = self.snapshot(["UpdateConfigurationTests"])
        for name in names:
            path = self.root / name
            original = path.read_bytes()
            with self.subTest(path=name):
                try:
                    path.write_bytes(original + b" general input mutation")
                    self.assertNotEqual(before, self.snapshot(["UpdateConfigurationTests"]))
                finally:
                    path.write_bytes(original)

    def test_parent_keys_are_explicit_relative_paths(self):
        snapshot = self.snapshot(["UpdateConfigurationTests"])
        self.assertEqual({key for key in snapshot if key.startswith("../")},
                         {"../README.md", "../docs/RELEASING.md", "../.github/workflows/stable-latest-downloads.yml"})
        self.assertFalse(any(Path(key).is_absolute() for key in snapshot))

    def test_order_duplicate_suites_and_unchanged_inputs_are_stable(self):
        first = self.snapshot(["UpdateConfigurationTests", "DomainTests"])
        second = self.snapshot(["DomainTests", "UpdateConfigurationTests", "DomainTests"])
        self.assertEqual(first, second)
        self.assertEqual(list(first), list(second))
        self.assertEqual(first, self.snapshot(["UpdateConfigurationTests", "DomainTests"]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runner", type=Path, default=RUNNER)
    parser.add_argument("--update-test", type=Path, default=UPDATE_TEST)
    args, remaining = parser.parse_known_args()
    RUNNER, UPDATE_TEST = args.runner.resolve(), args.update_test.resolve()
    if not RUNNER.is_file() or not UPDATE_TEST.is_file():
        parser.error("--runner and --update-test must identify the files being reviewed")
    unittest.main(argv=[__file__, *remaining])
