#!/usr/bin/env python3
"""Enforce selected DaBin ownership contracts without building or running it.

These lexical contracts prevent concrete boundary regressions. They do not
claim compiler-enforced modules or exhaustive semantic dependency analysis.
"""
import argparse
import datetime
import hashlib
import json
from pathlib import Path
import re

from project_inventory import ROOT, fingerprint
from swift_source_scan import SwiftSourceError, code_only, declaration_body, extension_bodies, identifiers


EFFECT_OWNERS = {
    "AppState", "CaptureStore", "CaptureRepository", "WorkspaceStore", "InputService",
    "PreviewService", "ContentIndexService", "ReminderService", "NSApplication",
    "NSApp", "NSWindow", "NSView", "NSWorkspace", "NSEvent", "NotificationCenter",
    "UserDefaults", "FileManager", "FileHandle", "URLSession", "Process", "Timer", "Task",
    "NSPanel", "NSColor", "View", "Color", "AnyCancellable", "Publisher",
    "ApplicationCoordinator", "ApplicationSessionEvents", "VoiceSessionTermination",
    "TaskFocusCoordinator", "VoiceRecordingCoordinator", "VoiceTranscriptionController",
    "VoiceTranscriptionService", "CaptureClipboardService", "AIWorkSyncController",
    "ReMarkableSyncController", "ClipboardRetentionService",
}
POLICIES = [
    ("navigation.snapshot", "NavigationHistory.swift", "NavigationReconciliation", EFFECT_OWNERS | {"Capture"}),
    ("task.planning", "TaskPlanning.swift", "TaskPlanningPolicy", EFFECT_OWNERS),
    ("capture.payload", "CaptureSnapshotPayload.swift", "CaptureSnapshotPayload",
     EFFECT_OWNERS | {"Capture"}),
    ("ai.connection", "AIWorkConnection.swift", "AIWorkConnection", EFFECT_OWNERS),
    ("ai.selection", "AIWorkConnection.swift", "AIWorkProjectSelection", EFFECT_OWNERS),
    ("ai.chat.review", "CodexChatReview.swift", "CodexChatReview", EFFECT_OWNERS),
]
# These are ownership declarations, not a diagnostic allowlist: a new database
# owner is an architecture change that must update this contract explicitly.
CONSTRUCTION_OWNERS = {
    "CaptureStore": {"ApplicationCoordinator.swift", "DaBinMain.swift"},
    "WorkspaceStore": {"CaptureStore.swift"},
    "CaptureRepository": {"CaptureStore.swift"},
    "NSPersistentContainer": {"CaptureRepository.swift"},
}
PROTOCOL_EFFECTS = EFFECT_OWNERS | {"Capture", "FluidAudio"}
IMPORTS = r"\bimport\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(\w+)"
FOUNDATION_IO_CALLS = [
    r"\b(?:Data|NSData|String|NSString)\s*(?:\.\s*init\s*)?\(\s*contentsOf(?:File|URL)?\s*:",
    r"\.\s*write\s*\(\s*to(?:File|URL)?\s*:",
]


def check_sources(sources):
    """Accept relative-name/source-text data so tests never touch user files."""
    findings, scanned = [], {}

    def finding(rule, path, message, offset=0):
        line = sources.get(path, "")[:offset].count("\n") + 1
        findings.append({"rule": rule, "path": path, "line": line, "message": message})

    def check_foundation_io(rule, path, code, offset=0):
        for pattern in FOUNDATION_IO_CALLS:
            for call in re.finditer(pattern, code):
                finding(rule, path, "Value policies and helper wire types cannot perform Foundation file I/O", offset + call.start())

    for path, source in sorted(sources.items()):
        try:
            scanned[path] = code_only(source)
        except SwiftSourceError as error:
            finding("swift.lexical", path, str(error))

    for rule, filename, name, forbidden in POLICIES:
        path = "Sources/DaBin/" + filename
        code = scanned.get(path)
        if code is None:
            finding(rule, path, "Protected policy source is missing or unreadable")
            continue
        for imported in re.finditer(IMPORTS, code):
            if imported.group(1) != "Foundation":
                finding(rule, path, "Policy source may import Foundation only", imported.start(1))
        try:
            body, offset = declaration_body(code, name)
        except SwiftSourceError as error:
            finding(rule, path, str(error))
            continue
        bodies = [(path, body, offset)]
        try:
            for extension_path, extension_code in scanned.items():
                bodies.extend((extension_path, body, offset)
                              for body, offset in extension_bodies(extension_code, name))
        except SwiftSourceError as error:
            finding(rule, extension_path, str(error))
        for body_path, body, offset in bodies:
            for token in identifiers(body):
                if token.group() in forbidden:
                    finding(rule, body_path, f"{name} cannot depend on {token.group()}", offset + token.start())
            check_foundation_io(rule, body_path, body, offset)

    for path, code in scanned.items():
        if not path.startswith("Sources/DaBin/"):
            continue
        filename = Path(path).name
        # Meeting content must never acquire a hosted inference, upload, browser
        # or legacy network-capable speech path. Explicit system asset setup is
        # separate; actual generation stays on SystemLanguageModel.default.
        if filename.startswith("Meeting"):
            forbidden = {"URLSession", "URLRequest", "NWConnection", "NWListener", "WebSocket", "Process",
                         "WKWebView", "SFSpeechRecognizer", "CloudKit", "Network", "WebKit"}
            for token in identifiers(code):
                if token.group() in forbidden:
                    finding("meeting.local-only", path, f"Meeting processing cannot depend on {token.group()}", token.start())
        for name, owners in CONSTRUCTION_OWNERS.items():
            construction = r"\b" + name + r"\s*(?:\.\s*init\s*)?\("
            for match in re.finditer(construction, code):
                if filename not in owners:
                    finding("storage.construction", path,
                            f"{name} construction belongs to {', '.join(sorted(owners))}", match.start())
        for imported in re.finditer(IMPORTS, code):
            if imported.group(1) == "FluidAudio":
                finding("voice.helper", path, "FluidAudio belongs to VoiceTools, not the main application", imported.start(1))

    path = "Sources/DaBin/VoiceTranscriptionTypes.swift"
    if path not in scanned:
        finding("voice.protocol", path, "Shared helper protocol source is missing or unreadable")
    else:
        for imported in re.finditer(IMPORTS, scanned[path]):
            if imported.group(1) != "Foundation":
                finding("voice.protocol", path, "The helper wire format may import Foundation only", imported.start(1))
        for token in identifiers(scanned[path]):
            if token.group() in PROTOCOL_EFFECTS:
                finding("voice.protocol", path, f"The helper wire format cannot depend on {token.group()}", token.start())
        check_foundation_io("voice.protocol", path, scanned[path])
    return findings


def inspect(root):
    paths = sorted((root / "Sources/DaBin").glob("*.swift"))
    sources = {str(path.relative_to(root)): path.read_text() for path in paths}
    inputs = {name: hashlib.sha256(source.encode()).hexdigest() for name, source in sources.items()}
    for name in ("check_architecture.py", "swift_source_scan.py", "project_inventory.py"):
        path = Path(__file__).with_name(name)
        inputs["scripts/" + name] = hashlib.sha256(path.read_bytes()).hexdigest()
    findings = check_sources(sources)
    return {"schemaVersion": 1, "recordedUTC": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "status": "passed" if not findings else "failed", "scope": "Selected lexical ownership contracts, not exhaustive Swift semantic or module dependency enforcement",
            "sourceCount": len(sources), "sourceFingerprint": fingerprint(inputs), "inputs": inputs,
            "rules": [rule for rule, *_ in POLICIES] + ["storage.construction", "voice.helper", "voice.protocol", "meeting.local-only"],
            "findings": findings}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--report-output", type=Path)
    args = parser.parse_args()
    report = inspect(args.root.resolve())
    if args.report_output:
        with args.report_output.open("x") as stream:
            json.dump(report, stream, indent=2)
            stream.write("\n")
    for finding in report["findings"]:
        print(f"{finding['path']}:{finding['line']}: {finding['rule']}: {finding['message']}")
    print(f"Architecture {report['status']}: {len(report['findings'])} violations across {report['sourceCount']} source files")
    return 0 if report["status"] == "passed" else 1


if __name__ == "__main__":
    raise SystemExit(main())
