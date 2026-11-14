"""Short owned Python process fixtures; never invoke Swift, Xcode, or an app."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import run_qa


class QAProcessCleanupTests(unittest.TestCase):
    def test_timeout_stops_term_ignoring_descendant_and_preserves_other_group(self):
        with tempfile.TemporaryDirectory(prefix="DaBinOwnedProcessQA-") as temporary:
            root = Path(temporary)
            identity = root / "child.json"
            heartbeat = root / "heartbeat.txt"
            child = root / "child.py"
            child.write_text("import json,os,signal,sys,time\nfrom pathlib import Path\n"
                "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
                "Path(sys.argv[1]).write_text(json.dumps({'pid':os.getpid(),'group':os.getpgrp()}))\n"
                "while True:\n Path(sys.argv[2]).write_text(str(time.monotonic()))\n time.sleep(0.01)\n")
            parent = root / "parent.py"
            parent.write_text("import subprocess,sys,time\n"
                "subprocess.Popen([sys.executable,sys.argv[1],sys.argv[2],sys.argv[3]])\n"
                "print('owned compiler fixture started',flush=True)\ntime.sleep(30)\n")
            unrelated = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"], start_new_session=True)
            try:
                with mock.patch.object(run_qa, "ROOT", root):
                    result = run_qa.operation([sys.executable, parent, child, identity, heartbeat], root / "timeout.log", 0.75)
                self.assertEqual(result["status"], "timed_out")
                self.assertIsNone(result["exitCode"])
                self.assertEqual(result["timeoutSeconds"], 0.75)
                self.assertIn("deadlineAtUTC", result)
                receipt = result["timeoutCleanup"]
                self.assertTrue(receipt["termSent"] and receipt["killSent"] and receipt["leaderReaped"])
                self.assertEqual(receipt["errors"], [])
                self.assertEqual(json.loads(identity.read_text())["group"], receipt["processGroup"])
                last = heartbeat.read_bytes()
                time.sleep(0.1)
                self.assertEqual(heartbeat.read_bytes(), last, "The compiler child must stop running too")
                self.assertIsNone(unrelated.poll(), "A separate process group using the same executable must remain alive")
                self.assertIn("owned compiler fixture started", (root / "timeout.log").read_text())
            finally:
                unrelated.terminate()
                unrelated.wait(timeout=2)
                if identity.exists():
                    own = json.loads(identity.read_text())
                    try:
                        if os.getpgid(own["pid"]) == own["group"]:
                            os.kill(own["pid"], signal.SIGKILL)
                    except ProcessLookupError:
                        pass

    def test_success_and_launch_failure_keep_their_original_status(self):
        with tempfile.TemporaryDirectory(prefix="DaBinOwnedProcessQA-") as temporary:
            root = Path(temporary)
            with mock.patch.object(run_qa, "ROOT", root):
                passed = run_qa.operation([sys.executable, "-c", "print('completed')"], root / "pass.log", 2)
                missing = run_qa.operation([root / "does-not-exist"], root / "missing.log", 2)
            self.assertEqual(passed["status"], "passed")
            self.assertEqual(passed["exitCode"], 0)
            self.assertNotIn("timeoutCleanup", passed)
            self.assertEqual(missing["status"], "launch_failed")
            self.assertNotIn("timeoutCleanup", missing)


if __name__ == "__main__":
    unittest.main()
