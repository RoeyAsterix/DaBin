import base64
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
from uuid import uuid4


SCRIPT = Path(__file__).resolve().parents[1] / "Resources" / "export_codex_ai_work.py"
SPEC = importlib.util.spec_from_file_location("codex_export", SCRIPT)
exporter = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(exporter)
STAMP = 1756728000


def turn(identifier, text, items=(), timestamp=STAMP):
    return {"id": identifier, "status": "completed", "startedAt": timestamp,
            "items": [{"type": "userMessage", "content": [{"type": "text", "text": text}]}, *items]}


def file_change(path, kind, diff, status="completed", **kind_fields):
    return {"type": "fileChange", "status": status,
            "changes": [{"path": path, "kind": {"type": kind, **kind_fields}, "diff": diff}]}


class ExporterTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        self.workspace = self.root / "selected"
        self.workspace.mkdir()
        self.output = self.root / "receipts"
        self.output.mkdir()
        self.thread = {"id": "parent", "cwd": str(self.workspace), "name": "Proposal",
                       "createdAt": STAMP, "updatedAt": STAMP + 86400}
        self.original = turn("1", "Draft the proposal", [file_change("proposal.md", "add", "# Price\n")])
        self.revision = turn("2", "Shorten the pricing", [file_change("proposal.md", "update", "@@ -1 +1 @@")],
                             STAMP + 86400)

    def receipt_files(self):
        return {x["turnID"]: x for path in self.output.glob("*.dabin-ai.json")
                for x in [json.loads(path.read_bytes())]}

    def test_mcp_servers_describe_only_calls_in_this_turn(self):
        items = [{"type": "mcpToolCall", "status": "completed", "server": "figma", "arguments": {"token": "DO_NOT_EXPORT"}},
                 {"type": "mcpToolCall", "status": "failed", "server": "figma"},
                 {"type": "mcpToolCall", "status": "inProgress", "server": "pending"},
                 {"type": "mcpToolCall", "status": "completed", "server": "https://private.test/"},
                 {"type": "agentMessage", "text": "mentioning slack does not record an invocation"}]
        result = exporter.make_receipt(self.thread, turn("m1", "Draft it", items), self.workspace, None)
        self.assertEqual(result["mcpServers"], ["figma"])
        self.assertNotIn("DO_NOT_EXPORT", json.dumps(result))
        other = exporter.make_receipt(self.thread, turn("m2", "Open figma"), self.workspace, None)
        self.assertNotIn("mcpServers", other)

    def fake_server(self):
        # A real stdio child checks every method and pages both sorts of results.
        data = self.root / "fixture.json"
        fake = self.root / "codex"
        fake.write_text("#!" + sys.executable + "\n" + textwrap.dedent("""
            import json, pathlib, sys
            root = pathlib.Path(__file__).parent
            for line in sys.stdin:
                fixture = json.loads((root / "fixture.json").read_text())
                request = json.loads(line)
                with (root / "calls").open("a") as log:
                    print(json.dumps(request), file=log)
                method = request["method"]
                if method == "initialized": continue
                params = request["params"]
                if method == "initialize": result = {"userAgent": "fixture"}
                elif method == "thread/list":
                    assert params["cwd"] == fixture["cwd"]
                    rows = [] if params.get("archived") else fixture["threads"]
                elif method == "thread/turns/list":
                    assert params["itemsView"] == "full"
                    rows = fixture["turns"][params["threadId"]]
                else: raise RuntimeError("Unexpected RPC " + method)
                if method != "initialize":
                    index = int(params.get("cursor", 0))
                    result = {"data": rows[index:index+1],
                              "nextCursor": str(index + 1) if index + 1 < len(rows) else None}
                print(json.dumps({"id": request["id"], "result": result}), flush=True)
        """))
        fake.chmod(0o700)
        return data, fake

    def test_cli_scoping_forks_pagination_dates_and_restart(self):
        data, fake = self.fake_server()
        fork = dict(self.thread, id="child", forkedFromId="parent")
        foreign = dict(self.thread, id="outside", cwd=str(self.root))
        data.write_text(json.dumps({"cwd": str(self.workspace), "threads": [fork, foreign, self.thread], "turns": {
            "parent": [self.original, self.revision], "child": [self.original, turn("3", "Follow up")],
        }}))
        args = [sys.executable, str(SCRIPT), "--workspace", str(self.workspace),
                "--output", str(self.output), "--include-history"]
        env = dict(os.environ, PATH=str(fake.parent) + os.pathsep + os.environ["PATH"])
        first = subprocess.run(args, capture_output=True, text=True, env=env, timeout=10, check=True)
        self.assertIn("Saved 3 receipts", first.stdout)
        files = self.receipt_files()
        self.assertEqual(len(list(self.output.iterdir())), 3)
        self.assertEqual(files["1"]["threadID"], "parent")
        self.assertEqual(files["3"]["parentThreadID"], "parent")
        self.assertEqual(base64.b64decode(files["1"]["outputs"][0]["contentBase64"]), b"# Price\n")
        self.assertNotIn("contentBase64", files["2"]["outputs"][0])
        self.assertEqual(files["2"]["prompt"], "Shorten the pricing")
        self.assertEqual(files["2"]["occurredAt"], "2025-09-02T12:00:00Z")
        self.assertEqual(files["3"]["outputs"], [])
        again = subprocess.run(args, capture_output=True, text=True, env=env, timeout=10, check=True)
        self.assertIn("Saved 0 receipts", again.stdout)
        calls = [json.loads(line) for line in (self.root / "calls").read_text().splitlines()]
        self.assertTrue(all(call.get("params", {}).get("threadId") != "outside" for call in calls))
        with exporter.AppServer(str(fake)) as server:
            future = self.root / "future"
            future.mkdir()
            exporter.export_once(server, self.workspace, future, STAMP + 1, {})
            self.assertEqual([json.loads(p.read_bytes())["turnID"] for p in future.iterdir()], ["2"])

    def test_watch_imports_new_work_and_survives_malformed_turn(self):
        data, fake = self.fake_server()
        current = {"cwd": str(self.workspace), "threads": [self.thread], "turns": {"parent": [self.original]}}
        data.write_text(json.dumps(current))
        env = dict(os.environ, PATH=str(fake.parent) + os.pathsep + os.environ["PATH"])
        process = subprocess.Popen(
            [sys.executable, str(SCRIPT), "--workspace", str(self.workspace), "--output", str(self.output),
             "--watch", "--include-history", "--interval", "1"], env=env,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )

        def wait_for(identifier):
            deadline = time.monotonic() + 7
            while time.monotonic() < deadline:
                if identifier in self.receipt_files():
                    return
                if process.poll() is not None:
                    break
                time.sleep(0.02)
            self.fail("The watcher did not export a new turn")

        try:
            wait_for("1")
            self.thread["updatedAt"] += 1
            bad = turn("bad", "malformed")
            bad["items"][0]["content"] = {"invalid": True}
            current["turns"]["parent"].extend([bad, self.revision])
            temp = self.root / "new-fixture.json"
            temp.write_text(json.dumps(current))
            os.replace(temp, data)
            wait_for("2")
            self.assertEqual(set(self.receipt_files()), {"1", "2"})
        finally:
            process.send_signal(signal.SIGINT)
            stdout, stderr = process.communicate(timeout=10)
        self.assertEqual(process.returncode, 0, stderr)
        self.assertIn("1 records could not be exported", stdout)

    def test_old_and_external_fork_turns_stay_outside_new_work(self):
        data, fake = self.fake_server()
        old = dict(self.thread, id="past", updatedAt=STAMP - 100)
        fork = dict(self.thread, id="fork", forkedFromId="unselected", createdAt=STAMP - 10)
        data.write_text(json.dumps({"cwd": str(self.workspace), "threads": [old, fork], "turns": {
            "fork": [turn("copied", "Private parent", timestamp=STAMP - 12), self.revision],
        }}))
        with exporter.AppServer(str(fake)) as server:
            self.assertEqual(exporter.export_once(server, self.workspace, self.output, STAMP - 20, {}), (1, 0))
        self.assertEqual(set(self.receipt_files()), {"2"})
        calls = [json.loads(line) for line in (self.root / "calls").read_text().splitlines()]
        self.assertTrue(all(call.get("params", {}).get("threadId") not in ("past", "unselected") for call in calls))

    def test_only_proven_changes_inside_workspace_and_final_states(self):
        (self.workspace / "link").symlink_to(self.root)
        (self.workspace / "proposal.md").write_text("unrelated newer bytes")
        records = [
            file_change("proposal.md", "add", "first version"),
            file_change("proposal.md", "update", "@@ ..."),
            file_change("failed.md", "add", "never created", "failed"),
            file_change("unapproved.md", "add", "declined", "declined"),
            file_change(str(self.root / "outside"), "add", "outside"),
            file_change("link/secret", "add", "linked outside"),
            file_change("../escape", "add", "outside"),
            file_change("https://example.org/x", "add", "remote"),
            file_change("bad\\path", "add", "unsupported separator"),
            file_change("old.md", "update", "@@ ...", move_path="new.md"),
            file_change("removed.md", "delete", "removed content"),
            {"type": "commandExecution", "status": "completed", "command": "touch guessed.pdf"},
        ]
        receipt = exporter.make_receipt(self.thread, turn("4", "Edit", records), self.workspace, None)
        self.assertEqual({o["path"]: o["operation"] for o in receipt["outputs"]},
                         {"proposal.md": "created", "old.md": "deleted", "new.md": "updated", "removed.md": "deleted"})
        self.assertTrue(all("contentBase64" not in o for o in receipt["outputs"]))
        self.assertIsNone(exporter.make_receipt(self.thread, dict(self.original, status="failed"), self.workspace, None))
        self.assertIsNone(exporter.make_receipt(self.thread, dict(self.original, startedAt=None), self.workspace, None))

    def test_receipt_bounds_timezone_and_atomic_replace(self):
        data = b"exact version\n"
        self.original["items"].append(file_change("huge", "add", "a" * (exporter.MAX_SNAPSHOT_BYTES + 1)))
        receipt = exporter.make_receipt(self.thread, self.original, self.workspace, None)
        self.assertNotIn("contentBase64", receipt["outputs"][1])
        self.assertTrue(exporter.write_receipt(self.output, receipt))
        dest = next(self.output.iterdir())
        dest.unlink()
        outside = self.root / "outside"
        outside.write_bytes(data)
        dest.symlink_to(outside)
        self.assertTrue(exporter.write_receipt(self.output, receipt))
        self.assertFalse(dest.is_symlink())
        self.assertEqual(outside.read_bytes(), data)
        self.assertEqual(dest.stat().st_mode & 0o077, 0)
        self.assertEqual(exporter.utc_timestamp("2025-09-01T13:00:00+01:00"), STAMP)
        with self.assertRaises(exporter.ExportError):
            exporter.make_receipt(self.thread, turn("tooBig", "x" * 131073), self.workspace, None)

    @unittest.skipUnless(shutil.which("codex"), "requires installed Codex CLI")
    def test_real_codex_reads_disposable_rollout_without_a_model(self):
        fixture = emit_codex_fixture(self.root / "real")
        files = {r["turnID"]: r for path in Path(fixture["receipts"]).glob("*.dabin-ai.json")
                 for r in [json.loads(path.read_bytes())]}
        self.assertEqual(set(files), {fixture["draftTurnID"], fixture["revisionTurnID"]})
        draft = files[fixture["draftTurnID"]]
        self.assertEqual(draft["prompt"], "Draft the price.")
        self.assertEqual(draft["threadID"], fixture["threadID"])
        self.assertEqual(base64.b64decode(draft["outputs"][0]["contentBase64"]), b"first\n")
        revision = files[fixture["revisionTurnID"]]
        self.assertEqual(revision["occurredAt"], "2025-09-02T12:00:00Z")
        by_path = {item["path"]: item for item in revision["outputs"]}
        self.assertNotIn("contentBase64", by_path["proposal.md"])
        self.assertEqual(base64.b64decode(by_path["pricing.txt"]["contentBase64"]), b"revised price\n")


def emit_codex_fixture(root):
    """Run the installed CLI offline on synthetic records and leave receipts for native integration QA."""
    if not root.is_absolute() or (root.exists() and any(root.iterdir())):
        raise ValueError("Choose a new or empty absolute fixture directory")
    root.mkdir(parents=True, exist_ok=True)
    root = root.resolve()
    workspace = root / "workspace"
    workspace.mkdir()
    receipts = root / "receipts"
    home = root / "isolated-codex"
    sessions = home / "sessions" / "2025" / "09" / "01"
    sessions.mkdir(parents=True)
    thread_id, draft_id, revision_id = [str(uuid4()) for _ in range(3)]
    stamp = "2025-09-01T12:00:00Z"
    meta = {"id": thread_id, "session_id": thread_id, "timestamp": stamp, "cwd": str(workspace),
            "originator": "codex", "cli_version": "0.153.4", "source": "cli", "model_provider": "openai"}
    records = [{"timestamp": stamp, "type": "session_meta", "payload": meta}]
    for turn_id, day, epoch, prompt, changes in [
        (draft_id, stamp, STAMP, "Draft the price.", {"proposal.md": {"type": "add", "content": "first\n"}}),
        (revision_id, "2025-09-02T12:00:00Z", STAMP + 86400, "Shorten the pricing section.", {
            "proposal.md": {"type": "update", "unified_diff": "@@ -1 +1 @@\n-first\n+short\n"},
            "pricing.txt": {"type": "add", "content": "revised price\n"},
        }),
    ]:
        events = [
            {"type": "task_started", "turn_id": turn_id, "started_at": epoch},
            {"type": "user_message", "message": prompt, "kind": "plain"},
            {"type": "patch_apply_end", "call_id": str(uuid4()), "turn_id": turn_id,
             "stdout": "", "stderr": "", "success": True, "status": "completed", "changes": changes},
            {"type": "task_complete", "turn_id": turn_id, "started_at": epoch,
             "completed_at": epoch + 10, "last_agent_message": "Done"},
        ]
        records.extend({"timestamp": day, "type": "event_msg", "payload": event} for event in events)
    rollout = sessions / f"rollout-2025-09-01T12-00-00-{thread_id}.jsonl"
    rollout.write_text("".join(json.dumps(row) + "\n" for row in records))
    env = {"PATH": os.environ["PATH"], "HOME": str(root), "CODEX_HOME": str(home), "TMPDIR": str(root)}
    # Index this handmade fixture first. Production uses only the user's chosen workspace index.
    seed = [
        {"method": "initialize", "id": 1, "params": {"clientInfo": {"name": "fixture", "version": "1"}}},
        {"method": "initialized"},
        {"method": "thread/list", "id": 2, "params": {"cwd": str(workspace)}},
    ]
    subprocess.run(["codex", "app-server", "--listen", "stdio://"], env=env, cwd=root, timeout=20,
                   input="".join(json.dumps(r) + "\n" for r in seed), capture_output=True, text=True, check=True)
    result = subprocess.run([sys.executable, str(SCRIPT), "--workspace", str(workspace),
                             "--output", str(receipts), "--include-history"], check=True,
                            env=env, cwd=root, capture_output=True, text=True, timeout=40)
    if len(list(receipts.glob("*.dabin-ai.json"))) != 2:
        raise RuntimeError("The isolated app-server did not export the two fixture turns: " + result.stdout)
    return {"workspace": str(workspace), "receipts": str(receipts), "threadID": thread_id,
            "draftTurnID": draft_id, "revisionTurnID": revision_id}


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--emit-fixture":
        print(json.dumps(emit_codex_fixture(Path(sys.argv[2]))))
    else:
        unittest.main()
