import importlib.util
import subprocess
from pathlib import Path
import tempfile
import unittest

script = Path(__file__).resolve().parents[2] / "scripts/build_voice_helper.py"
spec = importlib.util.spec_from_file_location("voice_builder", script)
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)


class HelperStagingTests(unittest.TestCase):
    def test_staging_strips_file_and_directory_metadata_and_keeps_siblings(self):
        with tempfile.TemporaryDirectory(prefix="DaBinVoiceStage-", dir="/private/tmp") as temporary:
            root = Path(temporary)
            source = root / "source.bundle"; source.mkdir()
            nested = source / "nested"; nested.mkdir()
            payload = nested / "data"; payload.write_bytes(b"fictional resource")
            payload.chmod(0o640)
            subprocess.run(["/usr/bin/xattr", "-w", "com.dabin.qa", "directory marker", str(source)], check=True)
            subprocess.run(["/usr/bin/xattr", "-w", "com.dabin.qa", "file marker", str(payload)], check=True)
            destination = root / "Helpers"; destination.mkdir()
            updater = destination / "DaBinUpdater"; updater.write_bytes(b"keep sibling")
            builder.stage_owned_tree(source, destination / source.name)
            copied = destination / source.name / "nested/data"
            self.assertEqual(copied.read_bytes(), payload.read_bytes())
            self.assertEqual(copied.stat().st_mode & 0o777, 0o640)
            self.assertNotIn("com.dabin.qa", subprocess.check_output(["/usr/bin/xattr", str(copied)], text=True))
            self.assertNotIn("com.dabin.qa", subprocess.check_output(["/usr/bin/xattr", str(destination / source.name)], text=True))
            self.assertEqual(updater.read_bytes(), b"keep sibling")

    def test_destination_symlink_is_rejected_before_copy(self):
        with tempfile.TemporaryDirectory(prefix="DaBinVoiceStage-", dir="/private/tmp") as temporary:
            root = Path(temporary)
            real = root / "real"; real.mkdir()
            link = root / "link"; link.symlink_to(real, target_is_directory=True)
            with self.assertRaises(ValueError):
                builder.reject_symlinks(link / "child")
            self.assertEqual(list(real.iterdir()), [])


if __name__ == "__main__": unittest.main()
