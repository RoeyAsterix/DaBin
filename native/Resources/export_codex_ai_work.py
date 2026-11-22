#!/usr/bin/env python3
"""Export a selected workspace's Codex work to a folder watched by DaBin."""
from __future__ import annotations

import argparse
import base64
import hashlib
from graphlib import CycleError, TopologicalSorter
import json
import os
from pathlib import Path
import selectors
import subprocess
import sys
import tempfile
import time
import unicodedata
from datetime import datetime, timezone


MAX_SNAPSHOT_BYTES = 10 * 1024 * 1024
MAX_RESPONSE_BYTES = 64 * 1024 * 1024


class ExportError(Exception):
    pass


class RPCError(ExportError):
    def __init__(self, method, code):
        super().__init__(f"Codex rejected {method} (code {code}).")
        self.code = code


class AppServer:
    """One local stdio connection. The client only sends handshake and history reads."""

    def __init__(self, executable="codex", timeout=30):
        self.process = subprocess.Popen(
            [executable, "app-server", "--listen", "stdio://", "-c", "analytics.enabled=false"],
            cwd="/", stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        )
        self.selector = selectors.DefaultSelector()
        self.selector.register(self.process.stdout, selectors.EVENT_READ)
        self.buffer = bytearray()
        self.request_id = 0
        self.timeout = timeout

    def __enter__(self):
        try:
            self.call("initialize", {"clientInfo": {"name": "dabin_export", "version": "1"}})
            self.send({"method": "initialized"})
        except BaseException:
            self.close()
            raise
        return self

    def __exit__(self, *_):
        self.close()

    def close(self):
        self.selector.close()
        try:
            self.process.stdin.close()
        except BrokenPipeError:
            pass
        try:
            self.process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        self.process.stdout.close()

    def send(self, message):
        self.process.stdin.write((json.dumps(message) + "\n").encode())
        self.process.stdin.flush()

    def call(self, method, params):
        self.request_id += 1
        self.send({"id": self.request_id, "method": method, "params": params})
        deadline = time.monotonic() + self.timeout
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise ExportError(f"Timed out reading {method} from Codex.")
            newline = self.buffer.find(b"\n")
            if newline == -1:
                if len(self.buffer) > MAX_RESPONSE_BYTES:
                    raise ExportError("Codex returned a response too large to read.")
                if not self.selector.select(remaining):
                    raise ExportError(f"Timed out reading {method} from Codex.")
                chunk = os.read(self.process.stdout.fileno(), 65536)
                if not chunk:
                    raise ExportError("Codex closed the history connection.")
                self.buffer.extend(chunk)
                continue
            raw = bytes(self.buffer[:newline])
            del self.buffer[:newline + 1]
            message = json.loads(raw)
            if not isinstance(message, dict):
                raise ExportError("Codex returned an invalid protocol message.")
            if message.get("id") != self.request_id or "method" in message:
                continue
            if "error" in message:
                error = message["error"]
                raise RPCError(method, error.get("code") if isinstance(error, dict) else None)
            result = message.get("result")
            if not isinstance(result, dict):
                raise ExportError(f"Codex returned an invalid result for {method}.")
            return result


def pages(client, method, params):
    seen = set()
    while True:
        page = client.call(method, params)
        if not isinstance(page.get("data"), list):
            raise ExportError(f"Codex returned an invalid page for {method}.")
        yield from page["data"]
        cursor = page.get("nextCursor")
        if cursor is None:
            return
        if not isinstance(cursor, str) or not cursor or cursor in seen:
            raise ExportError(f"Codex repeated an invalid pagination cursor for {method}.")
        seen.add(cursor)
        params = {**params, "cursor": cursor}


def stable_id(*parts):
    return hashlib.sha256(json.dumps(parts, ensure_ascii=False).encode()).hexdigest()


def bounded_text(value, limit):
    return isinstance(value, str) and bool(value.strip()) and len(value.encode()) <= limit


def has_control(text):
    return any(unicodedata.category(char) in ("Cc", "Cf") for char in text)


def valid_id(value):
    return bounded_text(value, 512) and not has_control(value) and not any(c.isspace() for c in value)


def relative_path(workspace, raw):
    if not isinstance(raw, str) or not raw or "\\" in raw or "://" in raw or has_control(raw):
        return None
    try:
        given = workspace / raw
        given.resolve().relative_to(workspace)  # Exclude symlinks leading outside the selection.
        resolved = Path(os.path.normpath(given)).relative_to(workspace)
    except (ValueError, OSError, RuntimeError):
        return None
    if not resolved.parts or not bounded_text(str(resolved), 4096):
        return None
    if any(len(part.encode()) > 255 for part in resolved.parts):
        return None
    return str(resolved)


def collect_outputs(items, workspace, thread_id, turn_id):
    # One path can change more than once within a turn. Keep its final state.
    changed = {}
    for item in items:
        if item.get("type") != "fileChange" or item.get("status") != "completed":
            continue
        changes = item.get("changes")
        if not isinstance(changes, list):
            raise ExportError("A file-change item is malformed.")
        for change in changes:
            if not isinstance(change, dict) or not isinstance(change.get("kind"), dict):
                raise ExportError("A file-change item is malformed.")
            kind = change["kind"]
            action = kind.get("type")
            if action not in ("add", "update", "delete"):
                continue
            path = relative_path(workspace, change.get("path"))
            destination = kind.get("move_path")
            if action == "update" and destination is not None:
                if path is not None:
                    changed[path] = ("deleted", None)
                path = relative_path(workspace, destination)
            if path is None:
                continue
            if action == "add":
                # Codex's FileChange::Add places the entire UTF-8 file in diff.
                # Update diffs omit unchanged bytes and cannot prove a complete snapshot.
                text = change.get("diff")
                if not isinstance(text, str):
                    raise ExportError("Codex omitted the contents of a created file.")
                changed[path] = ("created", text.encode())
            elif action == "delete":
                changed[path] = ("deleted", None)
            else:
                previous = changed.get(path)
                op = "created" if previous and previous[0] == "created" else "updated"
                changed[path] = (op, None)
    outputs = []
    budget = MAX_SNAPSHOT_BYTES
    for path, (operation, content) in changed.items():
        output = {"id": stable_id(thread_id, turn_id, path), "path": path, "operation": operation}
        if content is not None and len(content) <= budget:
            output["contentBase64"] = base64.b64encode(content).decode("ascii")
            budget -= len(content)
        outputs.append(output)
    return outputs


def make_receipt(thread, turn, workspace, since):
    if turn.get("status") != "completed" or not valid_id(turn.get("id")):
        return None
    timestamp = turn.get("startedAt")
    if type(timestamp) is not int:
        timestamp = turn.get("completedAt")
    if type(timestamp) is not int or (since is not None and timestamp < since):
        return None
    try:
        occurred = datetime.fromtimestamp(timestamp, timezone.utc)
    except (OverflowError, OSError, ValueError):
        return None
    items = turn.get("items")
    if not isinstance(items, list) or not all(isinstance(item, dict) for item in items):
        raise ExportError("A turn has invalid history items.")
    prompts = []
    for item in items:
        if item.get("type") != "userMessage":
            continue
        content = item.get("content")
        if not isinstance(content, list) or not all(isinstance(part, dict) for part in content):
            raise ExportError("A turn has malformed prompt content.")
        parts = [part.get("text") for part in content if part.get("type") == "text"]
        if not all(isinstance(part, str) for part in parts):
            raise ExportError("A turn has malformed prompt text.")
        prompts.append("".join(parts))
    prompt = "\n\n".join(text for text in prompts if text.strip())
    if not prompt:
        return None
    if not bounded_text(prompt, 128 * 1024):
        raise ExportError("A turn exceeds the DaBin prompt size limit.")
    outputs = collect_outputs(items, workspace, thread["id"], turn["id"])
    if len(outputs) > 128:
        raise ExportError("A turn exceeds the DaBin output count limit.")
    title = thread.get("name")
    if not bounded_text(title, 1024) or has_control(title):
        title = "Codex conversation"
    receipt = {
        "schemaVersion": 1, "source": "Codex", "workspace": str(workspace),
        "threadID": thread["id"], "threadTitle": title,
        "turnID": turn["id"], "occurredAt": occurred.isoformat().replace("+00:00", "Z"),
        "prompt": prompt, "outputs": outputs,
    }
    servers = set()
    for item in items:
        if item.get("type") != "mcpToolCall" or item.get("status") not in ("completed", "failed"):
            continue
        server = item.get("server")
        if isinstance(server, str):
            server = server.strip()
            if (bounded_text(server, 128) and any(c.isalnum() for c in server)
                    and all(c.isalnum() or c in " ._-" for c in server)):
                servers.add(server)
    if servers:
        receipt["mcpServers"] = sorted(servers)[:64]
    if valid_id(thread.get("forkedFromId")) and thread["forkedFromId"] != thread["id"]:
        receipt["parentThreadID"] = thread["forkedFromId"]
    return receipt


def write_receipt(output_dir, receipt):
    key = stable_id(receipt["workspace"], receipt["source"], receipt["threadID"], receipt["turnID"])
    destination = output_dir / f"{key}.dabin-ai.json"
    payload = (json.dumps(receipt, ensure_ascii=False, separators=(",", ":")) + "\n").encode()
    if len(payload) > 16 * 1024 * 1024:
        raise ExportError("A turn exceeds the DaBin receipt size limit.")
    # The export directory can be shared. Never follow a preexisting receipt symlink.
    if not destination.is_symlink() and destination.is_file() and destination.stat().st_size == len(payload):
        with os.fdopen(os.open(destination, os.O_RDONLY | os.O_NOFOLLOW), "rb") as old:
            if old.read(len(payload)) == payload:
                return False
    with tempfile.NamedTemporaryFile(dir=output_dir, prefix=".dabin-", delete=False) as pending:
        path = Path(pending.name)
        try:
            pending.write(payload)
            pending.flush()
            os.fsync(pending.fileno())
        except BaseException:
            path.unlink(missing_ok=True)
            raise
    try:
        os.replace(path, destination)
    finally:
        path.unlink(missing_ok=True)
    return True


def load_turns(client, thread):
    params = {"threadId": thread["id"], "itemsView": "full", "sortDirection": "asc", "limit": 10}
    try:
        yield from pages(client, "thread/turns/list", params)
    except RPCError as error:
        # Older local stores retain classic rollouts without paginated turn reads.
        if error.code not in (-32601, -32600):
            raise
        history = client.call("thread/read", {"threadId": thread["id"], "includeTurns": True}).get("thread")
        if (not isinstance(history, dict) or history.get("id") != thread["id"]
                or history.get("cwd") != thread["cwd"] or not isinstance(history.get("turns"), list)):
            raise ExportError("Codex returned history for a different workspace or conversation.")
        yield from history["turns"]


def export_once(client, workspace, output_dir, since, cache):
    threads = {}
    for archived in (False, True):
        params = {"cwd": str(workspace), "archived": archived, "limit": 100, "useStateDbOnly": True,
                  "sourceKinds": ["cli", "exec", "vscode", "appServer"]}
        for thread in pages(client, "thread/list", params):
            if not isinstance(thread, dict):
                raise ExportError("Codex returned invalid thread metadata.")
            if thread.get("cwd") == str(workspace) and valid_id(thread.get("id")):
                threads[thread["id"]] = thread
    # Process each source-declared parent before a fork so replayed turns appear once.
    parents = {key: thread.get("forkedFromId") for key, thread in threads.items()
               if valid_id(thread.get("forkedFromId"))}
    graph = {key: [parents[key]] if parents.get(key) in threads else [] for key in threads}
    try:
        order = list(TopologicalSorter(graph).static_order())
    except CycleError:
        raise ExportError("Codex returned a cycle in its thread ancestry.") from None
    processed = {}
    unavailable = set()
    changed = 0
    rejected = 0
    for thread_id in order:
        thread = threads[thread_id]
        parent = parents.get(thread_id)
        updated_at = thread.get("updatedAt")
        if since is not None and type(updated_at) is int and updated_at < since:
            processed[thread_id] = set()
            continue
        inherited = processed.get(parent, set())
        signature = (thread.get("updatedAt"), thread.get("name"), parent, parent in unavailable)
        cached = cache.get(thread_id)
        if cached is not None and cached[0] == signature and cached[1] == inherited:
            turn_ids = cached[2]
        else:
            turn_ids = set(inherited)
            had_error = False
            recent = time.time() - 60
            pending = False
            try:
                for turn in load_turns(client, thread):
                    if not isinstance(turn, dict):
                        rejected += 1
                        had_error = True
                        continue
                    turn_id = turn.get("id")
                    if not valid_id(turn_id):
                        continue
                    turn_ids.add(turn_id)
                    if turn_id in inherited:
                        continue
                    if turn.get("status") == "inProgress":
                        pending = True
                        continue
                    # Classic forks can replay a parent's messages even when its workspace
                    # was never selected. Older/same-second inherited history stays private.
                    if parent and (parent not in threads or parent in unavailable):
                        created = thread.get("createdAt")
                        start = turn.get("startedAt")
                        if type(created) is not int or type(start) is not int or start <= created:
                            continue
                    try:
                        receipt = make_receipt(thread, turn, workspace, since)
                        if receipt and write_receipt(output_dir, receipt):
                            changed += 1
                    except ExportError:
                        rejected += 1
                        had_error = True
            except RPCError:
                # An unreadable thread must not hold up unrelated workspace history.
                unavailable.add(thread_id)
                rejected += 1
                had_error = True
            # A turn can finish within the same second an earlier scan saw. Delay caching it.
            updated = thread.get("updatedAt")
            if not had_error and not pending and type(updated) is int and updated < recent:
                cache[thread_id] = (signature, inherited, turn_ids)
            else:
                cache.pop(thread_id, None)
        processed[thread_id] = turn_ids
    for removed in cache.keys() - threads.keys():
        del cache[removed]
    return changed, rejected


def utc_timestamp(value):
    try:
        date = datetime.fromisoformat(value.replace("Z", "+00:00"))
        if date.tzinfo is None:
            raise ValueError()
        return date.timestamp()
    except (ValueError, OverflowError):
        raise argparse.ArgumentTypeError("use an ISO 8601 timestamp with a timezone")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workspace", required=True, type=Path, help="absolute Codex workspace path")
    parser.add_argument("--output", required=True, type=Path, help="absolute receipt folder selected in DaBin")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--since", type=utc_timestamp, help="include turns from this ISO 8601 time onward")
    mode.add_argument("--include-history", action="store_true", help="include all available workspace history")
    parser.add_argument("--watch", action="store_true", help="continue polling this workspace")
    parser.add_argument("--interval", type=int, default=30, help="seconds between checks (default 30)")
    args = parser.parse_args(argv)
    if not args.workspace.is_absolute() or not args.workspace.is_dir() or not args.output.is_absolute():
        parser.error("choose an existing absolute workspace and an absolute output folder")
    if args.interval < 1:
        parser.error("the interval must be a positive number of seconds")
    workspace = args.workspace.resolve()
    output_dir = args.output.resolve()
    if (len(str(workspace).encode()) > 4096 or has_control(str(workspace))
            or "\\" in str(workspace) or any(len(part.encode()) > 255 for part in workspace.parts)):
        parser.error("the workspace path cannot be represented in a DaBin receipt")
    cache = {}
    try:
        output_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        while True:
            try:
                with AppServer() as client:
                    while True:
                        changed, rejected = export_once(client, workspace, output_dir, args.since, cache)
                        if changed or rejected or not args.watch:
                            print(f"Saved {changed} receipts; {rejected} records could not be exported.", flush=True)
                        if not args.watch:
                            return 1 if rejected else 0
                        time.sleep(args.interval)
            except (ExportError, BrokenPipeError, json.JSONDecodeError) as error:
                print(f"Export failed: {error}", file=sys.stderr, flush=True)
                if not args.watch:
                    return 1
                time.sleep(args.interval)
    except KeyboardInterrupt:
        return 0
    except OSError as error:
        print(f"Cannot run the local Codex exporter: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
