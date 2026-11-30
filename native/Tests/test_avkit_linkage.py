"""AVKit build-route regressions; no compiler, native app, signing or network."""
import contextlib
import io
import json
from pathlib import Path
import runpy
import sys
import tempfile
import types
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import build_app


class CompileCommandCaptured(Exception):
    pass


class AVKitBuildLinkageTests(unittest.TestCase):
    def test_standalone_app_links_native_player_framework_in_debug_and_release(self):
        for configuration in ("Debug", "Release"):
            with self.subTest(configuration=configuration), tempfile.TemporaryDirectory(prefix="dabin-linkage-") as temporary:
                root = Path(temporary).resolve()
                commands = []
                def capture_command(arguments, **kwargs):
                    commands.append([str(value) for value in arguments])
                    if "swiftc" in arguments:
                        raise CompileCommandCaptured()
                with mock.patch.object(build_app, "ROOT", root), \
                     mock.patch.object(build_app, "run_search_input_gate", return_value=({}, {})), \
                     mock.patch.object(build_app, "build_inventory", return_value={"synthetic": "unchanged"}), \
                     mock.patch.object(build_app, "sources", return_value=[root / "Fictional.swift"]), \
                     mock.patch.object(build_app, "output", return_value="fictional SDK"), \
                     mock.patch.object(build_app, "run", side_effect=capture_command), \
                     mock.patch.object(build_app.os, "chdir"), \
                     mock.patch.object(sys, "argv", ["build_app.py", "--configuration", configuration]):
                    with self.assertRaises(CompileCommandCaptured):
                        build_app.main()
                self.assertEqual(len(commands), 2)
                command = commands[-1]
                self.assertEqual(command[:2], ["xcrun", "swiftc"])
                frameworks = [command[index + 1] for index, value in enumerate(command[:-1]) if value == "-framework"]
                self.assertEqual(frameworks.count("AVKit"), 1)
                self.assertIn(str(root / "Fictional.swift"), command)

    def test_generated_app_targets_link_native_player_in_both_configurations(self):
        generator = Path(__file__).resolve().parents[1] / "scripts/generate_project.py"
        with tempfile.TemporaryDirectory(prefix="dabin-project-linkage-") as temporary:
            root = Path(temporary).resolve()
            (root / "scripts").mkdir()
            script = root / "scripts/generate_project.py"
            script.write_text(generator.read_text())
            (root / "Config").mkdir()
            (root / "Config/AppStoreSigning.json").write_text(json.dumps({
                "bundleIdentifier": "example.fictional.dabin", "developmentTeam": "FICTIONAL"}))
            source = root / "Sources/DaBin/Fictional.swift"
            source.parent.mkdir(parents=True)
            source.write_text("struct Fictional {}\n")
            inventory = types.ModuleType("project_inventory")
            inventory.sources = lambda: [source]
            inventory.resources = lambda: []
            inventory.RESOURCE_TYPES = {}
            inventory.source_group = lambda path: "Application"
            with mock.patch.dict(sys.modules, {"project_inventory": inventory}), \
                 mock.patch.object(sys, "argv", [str(script)]), \
                 contextlib.redirect_stdout(io.StringIO()):
                runpy.run_path(str(script), run_name="__main__")
            project = (root / "DaBin.xcodeproj/project.pbxproj").read_text()
            app_configs = [line for line in project.splitlines() if 'PRODUCT_NAME = "DaBin";' in line]
            self.assertEqual(len(app_configs), 2)
            for line in app_configs:
                self.assertIn('OTHER_LDFLAGS = "$(inherited) -framework AVKit";', line)
            self.assertTrue(any("name = Debug;" in line for line in app_configs))
            self.assertTrue(any("name = Release;" in line for line in app_configs))


if __name__ == "__main__":
    unittest.main()
