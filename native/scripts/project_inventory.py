#!/usr/bin/env python3
"""Shared, deterministic inventory for local builds, QA, and the Xcode project."""
import argparse
import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TARGET = "arm64-apple-macosx14.0"
RESOURCE_TYPES = {
    "Resources/AIWorkClaude.svg": "image.svg",
    "Resources/AIWorkFigma.svg": "image.svg",
    "Resources/AppIcon.icns": "image.icns",
    "Resources/DaBinIslandReminder.png": "image.png",
    "Resources/DaBinWalkthroughRobot.png": "image.png",
    "Resources/PrivacyInfo.xcprivacy": "text.xml",
    "Resources/PrivacyPolicy.md": "text",
    "Resources/export_codex_ai_work.py": "text.script.python",
    "Resources/ReMarkableFormatNotices.txt": "text",
    "Resources/ZstandardLicense.txt": "text",
    "Resources/TinyCLIPNotices.txt": "text",
    "Resources/robot.svg": "image.svg",
}

def sources(include_main=True):
    result = sorted(ROOT.glob("Sources/DaBin/*.swift"))
    return result if include_main else [p for p in result if p.name != "DaBinMain.swift"]

def decoder_inputs(root):
    folder = root / "ThirdParty/Zstandard"
    return sorted(path for path in folder.rglob("*") if path.suffix in {".c", ".h", ".modulemap"})

def decoder_compile_command(root, output):
    return ["xcrun", "clang", "-target", TARGET, "-std=c99", "-O2", "-fvisibility=hidden",
            "-c", root / "ThirdParty/Zstandard/zstddeclib.c", "-o", output]

def resources():
    return [ROOT / name for name in sorted(RESOURCE_TYPES)]

def source_group(path):
    name = path.stem
    if name.startswith("LocalImage") and name != "LocalImageSearchControls": return "Services"
    if name == "SmartSearchQuery": return "State and Domain"
    if name in {"LocalAssistanceService", "LocalAssistanceContext", "AIToolDiscovery", "AIToolApplicationClassifier",
                "AIToolExportFolders", "AIToolExportDiscovery", "AIExportWatchFiles", "AIExportWatchController",
                "MCPCodexDeclarations", "MCPConfiguration", "MCPConfigurationAccess", "MCPToolCatalog",
                "MCPWorkspaceConfiguration", "MeetingHebrewTranscription", "MeetingRecapService", "MeetingAssistant", "MeetingContext", "MeetingContextIndex"}:
        return "Services"
    if name in {"MCPRecordedExchanges", "LocalAssistanceTasks", "ProjectAssistanceContext", "MeetingNotes", "MeetingCommitments", "MeetingDraft"}:
        return "State and Domain"
    if name.startswith("ReMarkable"):
        return "Interface" if name == "ReMarkableSettingsSection" else "Services"
    if name in {"DaBinMain", "AppDelegate", "AppComposition", "AppEnvironment", "AppDependencies", "StatusBarController"} or "Composition" in name or name.startswith("Application"):
        return "Application"
    if name in {"Domain", "AppState", "CaptureDrafts", "CaptureZoom", "AutoCaptureSettings", "HourlyCaptureFeed", "DayExport", "TaskPlanning", "TaskPlanningPolicy", "NavigationHistory", "NavigationReconciliation", "CardArchiveVisibility", "SearchTextIndex", "SearchTextCache", "VoiceCaptionMetadata", "VoiceTranscriptionTypes"}:
        return "State and Domain"
    if name in {"CaptureStore", "CaptureRepository", "CaptureSnapshotPayload", "CaptureRemoval", "DailyArchive", "OriginalFileStorage", "WorkspaceStore", "DraftArchive", "ArchiveBackup", "LocalMetadataReader", "ProjectManagement", "CardManagement", "ManagementTransaction", "VoicePendingArchive"}:
        return "Storage"
    if name in {"InputService", "PreviewService", "ContentIndexService", "ReminderService", "ReminderLifecycle", "PreviewRequest",
                "AutoCaptureService", "AutoCaptureFingerprint", "AppClipboard", "CaptureClipboard", "ScreenshotFolderMonitor", "ClipboardRetentionService"}:
        return "Services"
    if name in {"VoiceAudioRecorder", "VoiceSystemAudio", "VoiceAudioCheck", "VoiceTranscriptionService", "VoiceRecordingCoordinator", "VoiceTranscriptionController", "VoiceSessionTermination"}:
        return "Services"
    if name in {"CornerController", "CompactRecordingWindow", "CornerGeometry", "DesktopPresentation", "RobotView", "WindowDragHandle", "DailyCaptureView",
                "AutoCaptureRobotPresenter", "AutoCaptureRobotCelebration", "RobotLifecycle", "RobotAppFrameView", "VoiceRecordingRobotView"}:
        return "Desktop"
    return "Interface"

def hashes(paths):
    return {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in sorted(set(paths))}

def fingerprint(values):
    return hashlib.sha256(json.dumps(values, sort_keys=True, separators=(",", ":")).encode()).hexdigest()

def build_inventory():
    paths = sources() + resources() + decoder_inputs(ROOT) + [ROOT / "Resources/Info.plist", ROOT / "Resources/DaBin.entitlements",
                                     ROOT / "Resources/DaBinVoiceHelper.entitlements"]
    paths += sorted(ROOT.glob("scripts/*.py")) + sorted(ROOT.glob("scripts/*.sh"))
    paths += sorted(ROOT.glob("UpdateTools/*.swift"))
    paths += [ROOT / "VoiceTools/Package.swift", ROOT / "VoiceTools/Package.resolved"]
    generated_protocol = ROOT / "VoiceTools/Sources/DaBinVoiceHelper/VoiceTranscriptionTypes.swift"
    paths += [path for path in (ROOT / "VoiceTools/Sources").rglob("*")
              if path.is_file() and not path.name.startswith(".") and path != generated_protocol]
    paths += [path for path in (ROOT / "VoiceTools/Licenses").rglob("*")
              if path.is_file() and not path.name.startswith(".")]
    return hashes(paths)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--without-main", action="store_true")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    paths = sources(not args.without_main)
    if args.json:
        print(json.dumps(hashes(paths), indent=2, sort_keys=True))
    else:
        for path in paths:
            print(path.relative_to(ROOT))

if __name__ == "__main__":
    main()
