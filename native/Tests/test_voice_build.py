"""Owned offline packaging fixtures: no compiler, codesign, input device or network."""
import contextlib
import hashlib
import json
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import project_inventory
import build_app
import build_voice_helper
import stage_voice_helper
import package_notarized_distribution as distribution


class VoiceBuildTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="DaBinVoiceBuildTests-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.app = self.root / "DaBin.app"
        (self.app / "Contents").mkdir(parents=True)
        (self.root / "Resources").mkdir()
        self.entitlements = self.root / "Resources/DaBinVoiceHelper.entitlements"
        self.entitlements.write_bytes(plistlib.dumps(stage_voice_helper.HELPER_ENTITLEMENTS))
        self.commands = []

    def fake_build(self, destination, configuration, *, resource_destination=None):
        self.assertEqual(resource_destination, self.app / "Contents/Resources")
        resource_destination.mkdir(parents=True, exist_ok=True)
        destination.mkdir(parents=True, exist_ok=True)
        executable = destination / "DaBinVoiceHelper"
        executable.write_bytes(b"fictional arm64 executable")
        return {"helper": str(executable), "configuration": configuration, "modelsBundled": False,
                "sdkRevision": "fictional-revision", "sha256": hashlib.sha256(executable.read_bytes()).hexdigest()}

    def fake_run(self, command, **kwargs):
        self.commands.append(command)
        if "--force" in command:
            executable = Path(command[-1])
            if executable.is_file():
                executable.write_bytes(executable.read_bytes() + b" signed")

    def stage(self, *, sign=True, architecture="arm64"):
        with mock.patch.object(stage_voice_helper, "ROOT", self.root), \
             mock.patch.object(stage_voice_helper, "build_voice_helper", side_effect=self.fake_build), \
             mock.patch.object(stage_voice_helper.subprocess, "check_output", return_value=architecture), \
             mock.patch.object(stage_voice_helper.subprocess, "run", side_effect=self.fake_run):
            return stage_voice_helper.stage_voice_helper(self.app, "Release", "Fictional identity", sign=sign)

    def test_signs_the_embedded_executable_with_only_inherited_sandbox(self):
        receipt = self.stage()
        self.assertEqual(len(self.commands), 2)
        sign, verify = self.commands
        self.assertIn(str(self.entitlements), sign)
        self.assertIn("--options", sign)
        self.assertIn("runtime", sign)
        self.assertIn("--timestamp", sign)
        self.assertEqual(verify, ["codesign", "--verify", "--strict", str(self.app / "Contents/Helpers/DaBinVoiceHelper")])
        self.assertTrue(receipt["signed"])
        self.assertNotEqual(receipt["sha256"], receipt["stagedSHA256"])
        self.assertEqual(receipt["stagedSHA256"], hashlib.sha256(Path(receipt["helper"]).read_bytes()).hexdigest())

    def test_unsigned_store_compile_never_invokes_codesign(self):
        receipt = self.stage(sign=False)
        self.assertFalse(receipt["signed"])
        self.assertEqual(self.commands, [])

    def test_receipt_is_data_in_resources_not_unsigned_nested_code(self):
        receipt = self.stage()
        self.assertEqual(json.loads((self.app / "Contents/Resources/voice-helper-build.json").read_text()), receipt)
        self.assertFalse((self.app / "Contents/Helpers/voice-helper-build.json").exists())

    def test_refuses_symlinked_resources_destination_without_writing(self):
        outside = self.root / "outside"
        outside.mkdir()
        (outside / "preserved").write_bytes(b"unrelated bytes")
        (self.app / "Contents/Resources").symlink_to(outside, target_is_directory=True)
        with self.assertRaises(ValueError):
            self.stage()
        self.assertEqual({path.name for path in outside.iterdir()}, {"preserved"})
        self.assertEqual((outside / "preserved").read_bytes(), b"unrelated bytes")

    def test_resource_bundles_are_signed_before_helper_without_inheritance(self):
        bundle = self.app / "Contents/Helpers/FluidAudio_FluidAudio.bundle"
        bundle.mkdir(parents=True)
        self.stage()
        self.assertEqual(len(self.commands), 4)
        self.assertEqual(Path(self.commands[0][-1]), bundle)
        self.assertNotIn("--entitlements", self.commands[0])
        self.assertIn("--verify", self.commands[1])
        self.assertEqual(Path(self.commands[2][-1]).name, "DaBinVoiceHelper")
        self.assertIn("--entitlements", self.commands[2])

    def test_refuses_unexpected_architecture_and_extra_helper_entitlements(self):
        with self.assertRaises(ValueError):
            self.stage(architecture="arm64 x86_64")
        self.assertEqual(self.commands, [])
        self.entitlements.write_bytes(plistlib.dumps({**stage_voice_helper.HELPER_ENTITLEMENTS,
                                                      "com.apple.security.get-task-allow": True}))
        with self.assertRaises(ValueError):
            self.stage()
        self.assertEqual(self.commands, [])

    def test_refuses_symlinked_helper_destination(self):
        target = self.root / "unrelated"
        target.mkdir()
        (self.app / "Contents/Helpers").symlink_to(target, target_is_directory=True)
        with self.assertRaises(ValueError):
            self.stage()
        self.assertEqual(list(target.iterdir()), [])

    def test_fingerprint_includes_authored_helper_pin_and_licenses_only(self):
        names = [*project_inventory.RESOURCE_TYPES, "Resources/Info.plist", "Resources/DaBin.entitlements",
                 "Resources/DaBinVoiceHelper.entitlements", "VoiceTools/Package.swift", "VoiceTools/Package.resolved",
                 "Sources/DaBin/VoiceTranscriptionTypes.swift", "VoiceTools/Sources/DaBinVoiceHelper/Engine.swift",
                 "VoiceTools/Licenses/NOTICE.md", "VoiceTools/.build/generated.bin",
                 "VoiceTools/Sources/DaBinVoiceHelper/VoiceTranscriptionTypes.swift"]
        for name in names:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("fictional " + name)
        with mock.patch.object(project_inventory, "ROOT", self.root):
            before = project_inventory.build_inventory()
            excluded = [name for name in names if "/.build/" in name or name.endswith("DaBinVoiceHelper/VoiceTranscriptionTypes.swift")]
            for name in excluded:
                self.assertNotIn(name, before)
                (self.root / name).write_text("generated duplicate changed")
            self.assertEqual(before, project_inventory.build_inventory())
            for name in ["VoiceTools/Package.resolved", "VoiceTools/Sources/DaBinVoiceHelper/Engine.swift", "VoiceTools/Licenses/NOTICE.md"]:
                original = (self.root / name).read_bytes()
                (self.root / name).write_bytes(original + b" changed")
                after = project_inventory.build_inventory()
                self.assertEqual({key for key in before if before[key] != after[key]}, {name})
                (self.root / name).write_bytes(original)

    def test_notarization_resigns_voice_helper_before_outer_application(self):
        (self.app / "Contents/Helpers/DaBin Update.app").mkdir(parents=True)
        (self.app / "Contents/Helpers/DaBinVoiceHelper").write_bytes(b"fictional helper")
        (self.app / "Contents/Helpers/FluidAudio_FluidAudio.bundle").mkdir()
        events = []
        runner = mock.Mock()
        runner.require.return_value = ""
        with mock.patch.object(distribution, "sign_bundle", side_effect=lambda _, bundle, *args: events.append(bundle.name)), \
             mock.patch.object(distribution, "notarize_staple_and_assess", return_value="fictional-submission") as notary, \
             mock.patch.object(distribution, "validate_signature_details"):
            distribution.sign_notarize_and_validate_app(runner, self.app, "Fictional identity", "FICTIONAL", "unused", self.root)
        self.assertEqual(events, ["DaBin Update.app", "FluidAudio_FluidAudio.bundle", "DaBinVoiceHelper", "DaBin.app"])
        self.assertEqual(notary.call_args.args[1], self.app)


class VoiceDataLayoutTests(unittest.TestCase):
    """Exercise actual copies/migration, replacing only the Swift compiler calls."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="DaBinVoiceDataTests-", dir="/private/tmp")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.native = self.root / "native"
        self.package = self.native / "VoiceTools"
        self.binary_dir = self.root / "compiled"
        self.helpers = self.root / "DaBin.app/Contents/Helpers"
        self.resources = self.root / "DaBin.app/Contents/Resources"
        for directory in (self.native / "Sources/DaBin", self.package / "Sources/DaBinVoiceHelper",
                          self.package / "Licenses", self.binary_dir):
            directory.mkdir(parents=True)
        (self.native / "Sources/DaBin/VoiceTranscriptionTypes.swift").write_text("fictional protocol")
        (self.package / "Package.resolved").write_text(json.dumps({"pins": [{"state": {"revision": build_voice_helper.EXPECTED_REVISION}}]}))
        (self.package / "Licenses/NOTICE.md").write_text("Fictional SDK license")
        (self.binary_dir / "DaBinVoiceHelper").write_bytes(b"fictional helper executable")
        bundle = self.binary_dir / "FluidAudio_FluidAudio.bundle/Contents/Resources"
        bundle.mkdir(parents=True)
        (bundle / "fixture.txt").write_bytes(b"SDK resource")

    def build(self, *, separate=True):
        with mock.patch.object(build_voice_helper, "NATIVE", self.native), \
             mock.patch.object(build_voice_helper, "PACKAGE", self.package), \
             mock.patch.object(build_voice_helper.subprocess, "run") as compiler, \
             mock.patch.object(build_voice_helper.subprocess, "check_output", return_value=str(self.binary_dir)):
            result = build_voice_helper.build_voice_helper(self.helpers,
                resource_destination=self.resources if separate else None)
            self.assertEqual(compiler.call_count, 1)
            return result

    def test_standalone_default_still_places_data_beside_helper(self):
        self.build(separate=False)
        self.assertTrue((self.helpers / "VoiceLicenses/NOTICE.md").is_file())
        self.assertTrue((self.helpers / "voice-helper-build.json").is_file())
        self.assertFalse(self.resources.exists())

    def test_app_places_data_in_resources_and_sdk_bundle_beside_helper(self):
        self.build()
        self.assertEqual({path.name for path in self.helpers.iterdir()}, {"DaBinVoiceHelper", "FluidAudio_FluidAudio.bundle"})
        self.assertEqual((self.resources / "VoiceLicenses/NOTICE.md").read_text(), "Fictional SDK license")
        self.assertTrue((self.resources / "voice-helper-build.json").is_file())

    def test_incremental_migration_preserves_unrelated_helpers_and_resources(self):
        self.build(separate=False)
        updater = self.helpers / "DaBin Update.app/Contents"
        updater.mkdir(parents=True)
        (updater / "keep.txt").write_bytes(b"updater bytes")
        self.resources.mkdir()
        (self.resources / "keep.txt").write_bytes(b"application resource")
        self.build()
        self.assertFalse((self.helpers / "VoiceLicenses").exists())
        self.assertFalse((self.helpers / "voice-helper-build.json").exists())
        self.assertEqual((updater / "keep.txt").read_bytes(), b"updater bytes")
        self.assertEqual((self.resources / "keep.txt").read_bytes(), b"application resource")

    def test_legacy_unknown_contents_are_not_recursively_deleted(self):
        self.build(separate=False)
        unknown = self.helpers / "VoiceLicenses/unrelated.txt"
        unknown.write_bytes(b"preserve unrelated data")
        with self.assertRaisesRegex(ValueError, "Unrecognized legacy"):
            self.build()
        self.assertEqual(unknown.read_bytes(), b"preserve unrelated data")
        self.assertFalse(self.resources.exists())

    def test_legacy_symlink_is_refused_without_touching_target(self):
        self.build(separate=False)
        outside = self.root / "outside.txt"
        outside.write_bytes(b"preserve original")
        (self.helpers / "VoiceLicenses/link").symlink_to(outside)
        with self.assertRaisesRegex(ValueError, "symlink"):
            self.build()
        self.assertEqual(outside.read_bytes(), b"preserve original")

    def test_legacy_unrecognized_receipt_is_preserved(self):
        self.build(separate=False)
        receipt = self.helpers / "voice-helper-build.json"
        receipt.write_text('{"unrelated": true}')
        with self.assertRaisesRegex(ValueError, "Unrecognized legacy"):
            self.build()
        self.assertEqual(receipt.read_text(), '{"unrelated": true}')

    def test_data_destination_receipt_symlink_is_not_followed(self):
        self.resources.mkdir(parents=True)
        outside = self.root / "outside.json"
        outside.write_bytes(b"preserve receipt target")
        (self.resources / "voice-helper-build.json").symlink_to(outside)
        with self.assertRaisesRegex(ValueError, "symlink"):
            self.build()
        self.assertEqual(outside.read_bytes(), b"preserve receipt target")


class LocalVoiceBuildRootTests(unittest.TestCase):
    """Exercise the real local-builder handoff, with native commands replaced."""

    def invoke_builder(self, *, nested_symlink=False):
        class ReachedVoiceStage(Exception):
            pass

        with tempfile.TemporaryDirectory(prefix="DaBinLocalStageTests-", dir="/private/tmp") as temporary:
            root = Path(temporary).resolve()
            repository = root / "repository"
            (repository / "Resources").mkdir(parents=True)
            (repository / "Resources/Info.plist").write_bytes(plistlib.dumps({
                "CFBundleIdentifier": "com.dabin.mac", "CFBundleShortVersionString": "0.0.1", "CFBundleVersion": "1"}))
            stage = root / "owned-stage"; stage.mkdir()
            alias = root / "temporary-alias"; alias.symlink_to(stage, target_is_directory=True)
            outside = root / "unrelated"; outside.mkdir()
            (outside / "preserved").write_bytes(b"unrelated original")
            visited = []

            def voice_handoff(app, configuration, identity):
                # Resolve only the newly created owned staging root, before
                # constructing bundle children; never resolve arbitrary inputs.
                self.assertEqual(app, stage / "DaBin.app")
                self.assertEqual(configuration, "Release")
                destination = app / "Contents/Helpers"
                if nested_symlink:
                    destination.symlink_to(outside, target_is_directory=True)
                build_voice_helper.reject_symlinks(destination)
                visited.append(destination)
                raise ReachedVoiceStage()

            with mock.patch.object(build_app, "ROOT", repository), \
                 mock.patch.object(build_app.os, "chdir"), \
                 mock.patch.object(build_app, "run_search_input_gate", return_value=({}, {})), \
                 mock.patch.object(build_app, "build_inventory", return_value={}), \
                 mock.patch.object(build_app, "sources", return_value=[]), \
                 mock.patch.object(build_app, "resources", return_value=[]), \
                 mock.patch.object(build_app, "output", return_value="fictional SDK/compiler"), \
                 mock.patch.object(build_app, "run") as commands, \
                 mock.patch.object(build_app, "build_update_helper", return_value=None), \
                 mock.patch.object(build_app, "stage_voice_helper", side_effect=voice_handoff), \
                 mock.patch.object(build_app.tempfile, "TemporaryDirectory", return_value=contextlib.nullcontext(str(alias))), \
                 mock.patch.object(sys, "argv", ["build_app.py"]):
                if nested_symlink:
                    with self.assertRaisesRegex(ValueError, "symlink in the helper destination"):
                        build_app.main()
                else:
                    with self.assertRaises(ReachedVoiceStage):
                        build_app.main()
            self.assertEqual(len(visited), 0 if nested_symlink else 1)
            self.assertTrue((stage / "DaBin.app/Contents/Info.plist").is_file())
            self.assertEqual((outside / "preserved").read_bytes(), b"unrelated original")
            self.assertEqual({path.name for path in outside.iterdir()}, {"preserved"})
            self.assertEqual([str(call.args[0][1]) for call in commands.call_args_list], ["clang", "swiftc", "dsymutil"])
            self.assertFalse((repository / "build/DaBin.app").exists(), "The fixture stops before publishing an app")

    def test_local_builder_passes_canonical_owned_root_to_voice_staging(self):
        self.invoke_builder()

    def test_canonical_root_still_rejects_a_nested_helper_symlink(self):
        self.invoke_builder(nested_symlink=True)


if __name__ == "__main__":
    unittest.main()
