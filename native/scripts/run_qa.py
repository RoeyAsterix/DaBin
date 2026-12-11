#!/usr/bin/env python3
"""Run every requested suite and retain machine-readable results, including failures."""
import argparse
import datetime
import hashlib
import inspect
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import signal
import shutil
import stat
import subprocess
import tempfile
import time
from project_inventory import ROOT, TARGET, sources, resources, hashes, fingerprint, decoder_inputs, decoder_compile_command
from check_architecture import inspect as inspect_architecture

NONFOCUS = ["ProjectFileArchiveTests", "ExplorerTransferTests", "ExplorerQueryTests", "CaptureProvenanceTests", "TaskFocusTests", "ProjectPickerTests", "QuickAccessTests", "ProductFoundationTests", "ConnectedWorkflowTests", "WorkInboxTests", "WorkspaceTests", "ManualCaptureLifecycleTests", "ArchiveRecoveryTests", "ArchiveBackupTests", "ThemeSettingsTests", "PrivacyInformationTests", "DomainTests", "ArchiveLayoutTests",
            "ArchiveStoreTests", "DeferredArchiveRepairTests", "RepositoryBatchTests", "CaptureRemovalTests", "ServiceTests", "QAStorageScopedSaveTests",
            "QALifecycleTests", "ApplicationLifecycleTests", "PreviewLifecycleTests", "TaskStateTests", "TaskPlanningTests", "CaptureActionTests",
            "CaptureClipboardTests", "ClipboardRetentionTests", "CaptureTaskConversionTests",
            "LocalContentSearchTests", "LocalDOCXTextExtractorTests", "SearchScopeStateTests",
            "HourlyGroupingTests", "DayExportTests", "DayExportUITests", "WeeklyStateTests", "InputTests", "AutoCaptureServiceTests", "AutoCaptureRobotPresenterTests", "AutoCaptureRobotCelebrationTests",
            "SoftwareUpdateTests", "UpdateConfigurationTests", "RobotMotionTests", "IslandRobotChoreographyTests", "RobotLifecycleTests", "RobotAppFrameTests", "QuietOrbitRenderTests", "WalkthroughRobotPlaybackTests"]
NONFOCUS += ["AIWorkStoreTests", "AIWorkSyncTests", "AIProjectChatTests", "AIWorkPresentationTests",
             "CodexRolloutReaderTests", "CodexZstdInputTests", "CodexSessionMembershipTests", "CodexSessionFolderTests", "CodexAutomaticCaptureTests",
             "AIWorkWorkflowTests", "AIWorkConversationUITests", "AIProjectChatsUITests", "ClaudeChatImportTests", "FigmaMakeImportTests"]
NONFOCUS += ["AIImportDateTests", "AIToolDiscoveryTests", "AIToolClassificationTests"]
NONFOCUS += ["AIExportDiscoveryTests", "AIExportWatchTests", "AIExportBurstTests", "MCPConnectionTests", "MCPWorkspaceDiscoveryTests"]
NONFOCUS += ["HandoffExportTests", "LocalAssistanceServiceTests", "LocalAssistanceTaskTests"]
WINDOW = ["RedesignInteractionTests", "WindowResizeInteractionTests", "WindowTests", "WeeklyWindowTests", "FilterResizeTests", "RobotDropTests", "DailyCaptureTests", "HeaderInteractionTests", "WorkspaceWindowTests", "RobotWindowTransitionTests"]
WINDOW.append("DetailPreviewInteractionTests")
WINDOW.append("SmartSearchUITests")
WINDOW.append("TaskExternalAccessibilityTests")
WINDOW.append("CaptureDetailReadabilityTests")
WINDOW.append("CaptureDetailNavigationTests")
WINDOW.append("TaskPlanInteractionTests")
WINDOW += ["TaskCommentsPresentationTests", "LocalAssistanceReviewUITests"]
WINDOW.append("CaptureExtendedInteractionTests")
WINDOW.append("PreviewZoomOwnershipTests")
WINDOW.append("PreviewReadingPerformanceTests")
WINDOW.append("ExtendedMediaInteractionTests")
NONFOCUS.append("CaptureZoomStateTests")
NONFOCUS.append("CaptureReceiptLabelCacheTests")
WINDOW.append("CaptureTimestampPresentationTests")
WINDOW.append("RobotVisualConsistencyTests")
WINDOW.append("NativeTooltipPreferenceTests")
WINDOW.append("TooltipPresentationTests")
WINDOW.append("RobotCloseVisualTests")
WINDOW.append("CollectionCardPresentationTests")
WINDOW.append("TaskTimerRobotTests")
WINDOW.append("ExplorerCaptureCardPresentationTests")
WINDOW.append("AutoCaptureExplorerResponsivenessTests")
WINDOW.append("ExplorerKeyboardTests")
WINDOW.append("NotificationPresentationTests")
WINDOW.append("WindowChromePresentationTests")
WINDOW.append("ProjectRecordingRobotTests")
NONFOCUS.append("RobotProjectSignRenderTests")
NONFOCUS += ["AutoCaptureSignMotionTests", "AutoCaptureSignPresenterTests", "AutoCaptureSignRenderTests"]
NONFOCUS += ["CaptureOriginalFolderTests", "TaskPagePolicyTests", "CaptureCardPreviewTests"]
NONFOCUS += ["ProjectManagementTests", "CardManagementTests", "ManagementRecoveryTests"]
NONFOCUS += ["BackupRestoreRecoveryTests", "IndexedTextSnippetSelectionTests"]
NONFOCUS += ["NormalizedBodySearchTests", "BoundedTextSearchTests"]
NONFOCUS.append("WorkspaceLazyRowGroupsTests")
NONFOCUS.append("WorkspaceScrollerReservationTests")
NONFOCUS.append("DesktopPresentationTests")
NONFOCUS.append("OrbitThreadConnectionsTests")
NONFOCUS.append("OrbitProjectLinesTests")
WINDOW.append("ProjectManagementInteractionTests")
NONFOCUS += ["VoiceAudioRecorderTests", "VoiceCaptionStorageTests", "MeetingAssistantTests", "MeetingContextTests", "VoiceRecordingCoordinatorTests", "VoiceTranscriptionLifecycleTests", "VoiceQuitCoordinatorTests"]
NONFOCUS.append("TaskAttachmentDropTests")
NONFOCUS += ["ReMarkableLibraryTests", "ReMarkableSyncTests", "ReMarkableSafetyTests", "ReMarkableProjectMappingTests"]
WINDOW += ["ReMarkableSettingsTests", "AIToolsSettingsUITests", "AppearanceSettingsUITests"]
WINDOW.append("VoiceCaptionPlaybackTests")
WINDOW += ["VoiceRecordingRobotTests", "VoiceUIInteractionTests"]
NONFOCUS += ["SmartSearchTests", "LocalImageSearchTests"]
NONFOCUS.append("AppleIntelligenceConsentTests")
NONFOCUS.append("IslandPointerInteractionTests")
MODULE = "DaBinTestCore"
NONFOCUS.append("CapturePreviewPerformanceTests")
NONFOCUS.append("BoredRobotArtworkTests")
NONFOCUS.append("TooltipBehaviorTests")
NONFOCUS.append("SearchDateBoardTests")
NONFOCUS.append("SearchResultExcerptTests")
NONFOCUS += ["CaptureAnnotationTests", "ReminderAlertCoordinatorTests", "CommentDraftArchiveTests"]
NONFOCUS.append("ExternalTransferProcessTests")
NONFOCUS += ["ProjectWorkspaceStateTests", "ProjectWorkspaceExportTests", "ProjectWorkspaceViewTests"]
NONFOCUS += ["ProjectResumeTests", "CaptureAttachmentIndexTests"]
NONFOCUS.append("ProjectWorkspaceCardTests")
WINDOW.append("SearchWindowTests")
WINDOW.append("TaskPriorityTagTests")
WINDOW.append("LocalFileLocationTests")
WINDOW.append("NativeContentDragTests")
WINDOW.append("CaptionDragTests")
WINDOW.append("SearchInputTests")
WINDOW.append("AutoRecordIndicatorTests")
WINDOW.append("TimelineCalendarTests")
WINDOW.append("TodayTaskCardTests")
WINDOW.append("WeeklyLayoutTests")
WINDOW.extend(["OrbitHeaderInteractionTests", "OrbitProjectBoardTests"])
WINDOW.extend(["DailyGridLayoutTests", "CaptionCardDensityTests"])
NONFOCUS.append("NavigationHistoryTests")
WINDOW += ["WorkspaceZoomTests", "WorkspaceZoomLayoutTests", "WorkspaceInputTests", "WorkspaceZoomPerformanceTests", "ViewportLifecycleTests"]
WINDOW.append("NavigationGestureTests")
NONFOCUS += ["DurabilityStressTests", "FlowActionStressTests"]
NONFOCUS.append("MediaIntegrationTests")
NONFOCUS.append("RichNoteStorageTests")
WINDOW.append("VisualAnimationStressTests")
WINDOW.append("VideoPlaybackIntegrationTests")
WINDOW += ["ProjectBrowsingNavigationTests", "SnippetNamingInteractionTests"]
WINDOW.append("CardDeletionInteractionTests")
WINDOW.append("CaptionSelectionInteractionTests")
NONFOCUS.append("OutgoingFileBatchTests")
NONFOCUS.append("OutgoingFileSnapshotTests")
NONFOCUS.append("UpdateArchiveSecurityTests")
NONFOCUS += ["NativeBackingScaleTests", "WindowDraftDurabilityTests"]
WINDOW.append("DaBinMenuInteractionTests")
WINDOW.append("CrossDisplayStabilityTests")
WINDOW.append("RichNoteEditorTests")
WINDOW.append("ProjectSelectionKeyboardTests")
WINDOW.append("RobotPlacementTests")


# These native event loops can return before an async test finishes. A zero
# exit status is accepted only with their post-fixture, post-cleanup marker.
NATIVE_COMPLETION_MARKERS = {
    "SmartSearchUITests": "COMPLETE: SmartSearchUITests finished every fixture and cleanup",
    "AppearanceSettingsUITests": "COMPLETE: AppearanceSettingsUITests finished every fixture and cleanup",
    "AIToolsSettingsUITests": "COMPLETE: AIToolsSettingsUITests finished every fixture and cleanup",
    "DesktopPresentationTests": "COMPLETE: DesktopPresentationTests finished every fixture and cleanup",
    "OrbitHeaderInteractionTests": "COMPLETE: OrbitHeaderInteractionTests finished every fixture and cleanup",
    "OrbitProjectBoardTests": "COMPLETE: OrbitProjectBoardTests finished every fixture and cleanup",
    "AIWorkConversationUITests": "COMPLETE: AIWorkConversationUITests finished every fixture and cleanup",
    "AIProjectChatsUITests": "COMPLETE: AIProjectChatsUITests finished every fixture and cleanup",
    "VoiceRecordingRobotTests": "COMPLETE: VoiceRecordingRobotTests finished every fixture and cleanup",
    "VoiceUIInteractionTests": "COMPLETE: VoiceUIInteractionTests finished every fixture and cleanup",
    "TaskCommentsPresentationTests": "COMPLETE: TaskCommentsPresentationTests finished every fixture and cleanup",
    "LocalAssistanceReviewUITests": "COMPLETE: LocalAssistanceReviewUITests finished every fixture and cleanup",
    "DaBinMenuInteractionTests": "COMPLETE: DaBinMenuInteractionTests finished every fixture and cleanup",
    "ReMarkableSettingsTests": "COMPLETE: ReMarkableSettingsTests finished every fixture and cleanup",
    "TaskExternalAccessibilityTests": "COMPLETE: TaskExternalAccessibilityTests finished every fixture and cleanup",
    "RobotPlacementTests": "COMPLETE: RobotPlacementTests finished every fixture and cleanup",
    "ProjectSelectionKeyboardTests": "COMPLETE: ProjectSelectionKeyboardTests finished every fixture and cleanup",
    "RedesignInteractionTests": "COMPLETE: RedesignInteractionTests finished every fixture and cleanup",
    "RichNoteEditorTests": "COMPLETE: RichNoteEditorTests finished every fixture and cleanup",
    "CaptionSelectionInteractionTests": "COMPLETE: CaptionSelectionInteractionTests finished every fixture and cleanup",
    "NativeBackingScaleTests": "COMPLETE: NativeBackingScaleTests finished every fixture and cleanup",
    "WindowDraftDurabilityTests": "COMPLETE: WindowDraftDurabilityTests finished every fixture and cleanup",
    "CrossDisplayStabilityTests": "COMPLETE: CrossDisplayStabilityTests finished every fixture and cleanup",
    "ApplicationLifecycleTests": "COMPLETE: ApplicationLifecycleTests finished every fixture and cleanup",
    "AutoCaptureExplorerResponsivenessTests": "COMPLETE: AutoCaptureExplorerResponsivenessTests finished every fixture and cleanup",
    "AutoRecordIndicatorTests": "COMPLETE: AutoRecordIndicatorTests finished every fixture and cleanup",
    "CaptionDragTests": "COMPLETE: CaptionDragTests finished every fixture and cleanup",
    "CaptureDetailNavigationTests": "COMPLETE: CaptureDetailNavigationTests finished every fixture and cleanup",
    "CaptureDetailReadabilityTests": "COMPLETE: CaptureDetailReadabilityTests finished every fixture and cleanup",
    "CaptureExtendedInteractionTests": "COMPLETE: CaptureExtendedInteractionTests finished every fixture and cleanup",
    "PreviewZoomOwnershipTests": "COMPLETE: PreviewZoomOwnershipTests finished every fixture and cleanup",
    "PreviewReadingPerformanceTests": "COMPLETE: PreviewReadingPerformanceTests finished every fixture and cleanup",
    "CaptureTimestampPresentationTests": "COMPLETE: CaptureTimestampPresentationTests finished every fixture and cleanup",
    "CardDeletionInteractionTests": "COMPLETE: CardDeletionInteractionTests finished every fixture and cleanup",
    "CollectionCardPresentationTests": "COMPLETE: CollectionCardPresentationTests finished every fixture and cleanup",
    "DailyCaptureTests": "COMPLETE: DailyCaptureTests finished every fixture and cleanup",
    "DailyGridLayoutTests": "COMPLETE: DailyGridLayoutTests finished every fixture and cleanup",
    "CaptionCardDensityTests": "COMPLETE: CaptionCardDensityTests finished every fixture and cleanup",
    "DetailPreviewInteractionTests": "COMPLETE: DetailPreviewInteractionTests finished every fixture and cleanup",
    "ExplorerCaptureCardPresentationTests": "COMPLETE: ExplorerCaptureCardPresentationTests finished every fixture and cleanup",
    "ExplorerKeyboardTests": "COMPLETE: ExplorerKeyboardTests finished every fixture and cleanup",
    "ExtendedMediaInteractionTests": "COMPLETE: ExtendedMediaInteractionTests finished every fixture and cleanup",
    "ExternalTransferProcessTests": "COMPLETE: ExternalTransferProcessTests finished every fixture and cleanup",
    "LocalFileLocationTests": "COMPLETE: LocalFileLocationTests finished every fixture and cleanup",
    "NativeContentDragTests": "COMPLETE: NativeContentDragTests finished every fixture and cleanup",
    "NativeTooltipPreferenceTests": "COMPLETE: NativeTooltipPreferenceTests finished every fixture and cleanup",
    "NavigationGestureTests": "COMPLETE: NavigationGestureTests finished every fixture and cleanup",
    "NotificationPresentationTests": "COMPLETE: NotificationPresentationTests finished every fixture and cleanup",
    "OutgoingFileBatchTests": "COMPLETE: OutgoingFileBatchTests finished all native URL reads, copies, delayed reads and cleanup",
    "ProjectManagementInteractionTests": "COMPLETE: ProjectManagementInteractionTests finished every fixture and cleanup",
    "ProjectRecordingRobotTests": "COMPLETE: ProjectRecordingRobotTests finished every fixture and cleanup",
    "ProjectWorkspaceCardTests": "COMPLETE: ProjectWorkspaceCardTests finished every fixture and cleanup",
    "ProjectResumeTests": "COMPLETE: ProjectResumeTests finished every fixture and cleanup",
    "ProjectWorkspaceViewTests": "COMPLETE: ProjectWorkspaceViewTests finished every fixture and cleanup",
    "RobotCloseVisualTests": "COMPLETE: RobotCloseVisualTests finished every fixture and cleanup",
    "RobotVisualConsistencyTests": "COMPLETE: RobotVisualConsistencyTests finished every fixture and cleanup",
    "RobotWindowTransitionTests": "COMPLETE: RobotWindowTransitionTests finished every fixture and cleanup",
    "SearchInputTests": "COMPLETE: SearchInputTests finished every fixture and cleanup",
    "SnippetNamingInteractionTests": "COMPLETE: SnippetNamingInteractionTests finished every fixture and cleanup",
    "TaskPlanInteractionTests": "COMPLETE: TaskPlanInteractionTests finished every fixture and cleanup",
    "TaskPriorityTagTests": "COMPLETE: TaskPriorityTagTests finished every fixture and cleanup",
    "TaskTimerRobotTests": "COMPLETE: TaskTimerRobotTests finished every fixture and cleanup",
    "TimelineCalendarTests": "COMPLETE: TimelineCalendarTests finished every fixture and cleanup",
    "TodayTaskCardTests": "COMPLETE: TodayTaskCardTests finished every fixture and cleanup",
    "TooltipPresentationTests": "COMPLETE: TooltipPresentationTests finished every fixture and cleanup",
    "VideoPlaybackIntegrationTests": "COMPLETE: VideoPlaybackIntegrationTests finished every fixture and cleanup",
    "ViewportLifecycleTests": "COMPLETE: ViewportLifecycleTests finished every fixture and cleanup",
    "VisualAnimationStressTests": "COMPLETE: VisualAnimationStressTests finished every fixture and cleanup",
    "WeeklyLayoutTests": "COMPLETE: WeeklyLayoutTests finished every fixture and cleanup",
    "WindowChromePresentationTests": "COMPLETE: WindowChromePresentationTests finished every fixture and cleanup",
    "WorkspaceInputTests": "COMPLETE: WorkspaceInputTests finished every fixture and cleanup",
    "WorkspaceWindowTests": "COMPLETE: WorkspaceWindowTests finished every fixture and cleanup",
    "WorkspaceZoomLayoutTests": "COMPLETE: WorkspaceZoomLayoutTests finished every fixture and cleanup",
    "WorkspaceZoomPerformanceTests": "COMPLETE: WorkspaceZoomPerformanceTests finished every fixture and cleanup",
}

FIXTURE_ROOT_PARENT = Path("/private/tmp")
FIXTURE_ROOT_ENV = "DABIN_QA_FIXTURE_ROOT"
FIXTURE_ROOT_MARKER = "DABIN_QA_FIXTURE_ROOT: "
FIXTURE_CANONICAL_ROOT_MARKER = "DABIN_QA_FIXTURE_CANONICAL_ROOT: "
FIXTURE_ROOT_SWIFT = r'''
import Darwin

// Only the copied QA wrapper uses this explicit directory. Product storage and
// the canonical test source keep Foundation's normal temporary-directory API.
private enum DaBinQAFixtureDirectory {
    static let url: URL = {
        guard let path = ProcessInfo.processInfo.environment["DABIN_QA_FIXTURE_ROOT"] else {
            fatalError("The explicit QA fixture root was not forwarded to this process")
        }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let prefix = "/private/tmp/"
        let leaf = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : ""
        let standardizedRoot = root.standardizedFileURL
        let standardizedPath = standardizedRoot.path
        var details = stat(), standardizedDetails = stat()
        // Foundation can spell this physical directory as /tmp. Both URL forms
        // must identify the same private leaf; aliases alone are not rejection.
        guard path.hasPrefix(prefix), !leaf.isEmpty, leaf != ".", leaf != "..", !leaf.contains("/"),
              root.path == path,
              path.withCString({ Darwin.lstat($0, &details) }) == 0,
              details.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              details.st_uid == geteuid(),
              details.st_mode & 0o777 == 0o700,
              standardizedPath.withCString({ Darwin.lstat($0, &standardizedDetails) }) == 0,
              details.st_dev == standardizedDetails.st_dev,
              details.st_ino == standardizedDetails.st_ino else {
            fatalError("The explicit QA fixture root is no longer a private owned directory")
        }
        let markers = "DABIN_QA_FIXTURE_ROOT: " + root.path + "\n"
            + "DABIN_QA_FIXTURE_CANONICAL_ROOT: " + standardizedPath + "\n"
        FileHandle.standardOutput.write(Data(markers.utf8))
        return standardizedRoot
    }()
}
'''


def create_fixture_root(path):
    """Create one new private leaf under /private/tmp, never reuse or follow it."""
    path = Path(path)
    if not path.is_absolute() or ".." in path.parts or path.parent != FIXTURE_ROOT_PARENT:
        raise ValueError("--fixture-root requires a new direct child of /private/tmp without traversal")
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    parent = os.open(FIXTURE_ROOT_PARENT, flags)
    try:
        try:
            os.mkdir(path.name, 0o700, dir_fd=parent)
        except FileExistsError as error:
            raise ValueError("--fixture-root refuses an existing path, including symbolic links") from error
        descriptor = os.open(path.name, flags, dir_fd=parent)
        try:
            details = os.fstat(descriptor)
            if not stat.S_ISDIR(details.st_mode) or details.st_uid != os.geteuid():
                raise ValueError("--fixture-root must be an owned directory")
            os.fchmod(descriptor, 0o700)
            details = os.fstat(descriptor)
            return {"path": str(path), "createdByRunner": True, "uid": details.st_uid,
                    "mode": stat.S_IMODE(details.st_mode), "device": details.st_dev,
                    "inode": details.st_ino}
        finally:
            os.close(descriptor)
    finally:
        os.close(parent)


def verify_fixture_root(root):
    details = os.lstat(root["path"])
    if (not stat.S_ISDIR(details.st_mode) or details.st_uid != os.geteuid()
            or stat.S_IMODE(details.st_mode) != 0o700
            or (details.st_dev, details.st_ino) != (root["device"], root["inode"])):
        raise ValueError("The explicit fixture root changed ownership, permissions, identity, or type")


def rewrite_fixture_roots(source):
    """Adapt only known Swift expressions, leaving comments and literals intact."""
    expression = re.compile(r"(?:FileManager\.default|files)\.temporaryDirectory\b")
    string_literal = re.compile(r'(#{0,16})("""|")')
    output, replacements, index = [], 0, 0
    while index < len(source):
        start = index
        if source.startswith("//", index):
            end = source.find("\n", index)
            index = len(source) if end < 0 else end
        elif source.startswith("/*", index):
            depth, index = 1, index + 2
            while index < len(source) and depth:
                if source.startswith("/*", index): depth, index = depth + 1, index + 2
                elif source.startswith("*/", index): depth, index = depth - 1, index + 2
                else: index += 1
        else:
            literal = string_literal.match(source, index)
            if literal:
                hashes, quotes = literal.groups()
                index += len(literal.group())
                closing = quotes + hashes
                while index < len(source):
                    if source.startswith(closing, index): index += len(closing); break
                    if not hashes and source[index] == "\\": index += 2
                    else: index += 1
            else:
                match = expression.match(source, index)
                if match and (index == 0 or not (source[index - 1].isalnum() or source[index - 1] in "_.")):
                    output.append("DaBinQAFixtureDirectory.url")
                    replacements += 1; index = match.end(); continue
                index += 1
        output.append(source[start:index])
    return "".join(output), replacements


def test_wrapper(source, fixture_root=None):
    adapted, count = rewrite_fixture_roots(source) if fixture_root else (source, 0)
    adapter_hash = hashlib.sha256((FIXTURE_ROOT_SWIFT + inspect.getsource(rewrite_fixture_roots)).encode()).hexdigest()
    wrapper = f"@testable import {MODULE}\n" + (FIXTURE_ROOT_SWIFT if count else "") + adapted
    identity = {"enabled": fixture_root is not None, "adapterSHA256": adapter_hash if fixture_root else None,
                "replacementCount": count, "wrapperSHA256": hashlib.sha256(wrapper.encode()).hexdigest()}
    return wrapper, identity


def test_cache_name(name, test_hash, wrapper_identity):
    suffix = "-fixture-" + fingerprint(wrapper_identity)[:16] if wrapper_identity["enabled"] else ""
    return f"{name}-{test_hash[:16]}{suffix}"


def verify_fixture_receipt(suite, output, root):
    adapter = suite["fixtureAdapter"]
    if not root or not adapter["replacementCount"]:
        adapter["runtimeVerification"] = "not_required"
        return
    lines = output.splitlines()
    adapter["configuredRoot"] = root["path"]
    canonical = [line[len(FIXTURE_CANONICAL_ROOT_MARKER):] for line in lines
                 if line.startswith(FIXTURE_CANONICAL_ROOT_MARKER)]
    adapter["canonicalRoot"] = canonical[0] if len(canonical) == 1 else None
    allowed = {root["path"]}
    if Path(root["path"]).parent == Path("/private/tmp"):
        allowed.add(str(Path("/tmp") / Path(root["path"]).name))
    verified = False
    if FIXTURE_ROOT_MARKER + root["path"] in lines and adapter["canonicalRoot"] in allowed:
        try:
            verify_fixture_root(root)
            details = Path(adapter["canonicalRoot"]).lstat()
            verified = (stat.S_ISDIR(details.st_mode)
                        and details.st_dev == root["device"] and details.st_ino == root["inode"])
        except (OSError, ValueError):
            pass
    adapter["actualRootVerified"] = verified
    adapter["actualRoot"] = adapter["canonicalRoot"] if verified else None
    if suite["status"] == "passed" and not adapter["actualRootVerified"]:
        suite.update(status="fixture_root_unverified", failureReason="Copied fixture did not report using its explicit root")


def checkpoint_report(report, run_dir, report_output=None, initial=False):
    """Publish partial progress atomically; only the caller declares completion."""
    finished = [suite for suite in report["suites"] if suite["status"] != "not_requested"]
    report["passedSuites"] = sum(suite["status"] == "passed" for suite in finished)
    report["failedSuites"] = len(finished) - report["passedSuites"]
    completed = {suite["name"] for suite in finished}
    report["pendingSuiteNames"] = [name for name in report["requestedSuiteNames"] if name not in completed]
    payload = json.dumps(report, indent=2, sort_keys=True) + "\n"
    destinations = [run_dir / "report.json", ROOT / f"build/qa/latest-run-{report['distribution']}.json",
                    ROOT / "build/qa/latest-run.json"]
    if report_output and initial:
        with report_output.open("x") as stream: stream.write(payload)
    elif report_output:
        destinations.append(report_output)
    for destination in destinations:
        with tempfile.NamedTemporaryFile(mode="w", dir=destination.parent, prefix=".qa-report-", delete=False) as stream:
            temporary = Path(stream.name); stream.write(payload)
        try: os.replace(temporary, destination)
        finally: temporary.unlink(missing_ok=True)


def capture(arguments):
    try:
        return subprocess.check_output(arguments, text=True, stderr=subprocess.STDOUT).strip()
    except (OSError, subprocess.CalledProcessError) as error:
        return str(error)


def stop_owned_process_group(process):
    """Stop only the new session created by operation(), including its compiler children.

    Keep the leader unreaped until both signals have been sent, so its PID/PGID
    cannot be recycled while cleanup is in progress. No process-name matching.
    """
    cleanup = {"processGroup": process.pid, "termSent": False, "killSent": False,
               "leaderReaped": False, "errors": []}
    for kind, key in ((signal.SIGTERM, "termSent"), (signal.SIGKILL, "killSent")):
        try:
            os.killpg(process.pid, kind)
            cleanup[key] = True
        except ProcessLookupError:
            break
        except OSError as error:
            cleanup["errors"].append(str(error))
            break
        if kind == signal.SIGTERM:
            time.sleep(0.25)
    try:
        process.wait(timeout=5)
        cleanup["leaderReaped"] = True
    except subprocess.TimeoutExpired:
        cleanup["errors"].append("Owned process leader did not exit after group cleanup")
    return cleanup


def operation(arguments, log, timeout, environment=None):
    started = time.monotonic()
    deadline = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=timeout)
    cleanup = None
    with log.open("w") as stream:
        try:
            process = subprocess.Popen([str(arg) for arg in arguments], cwd=ROOT,
                                       stdout=stream, stderr=subprocess.STDOUT, env=environment,
                                       start_new_session=True)
            try:
                code = process.wait(timeout=timeout)
                status = "passed" if code == 0 else "failed"
            except subprocess.TimeoutExpired:
                cleanup = stop_owned_process_group(process)
                code, status = None, "timed_out"
            except BaseException:
                stop_owned_process_group(process)
                raise
        except OSError as error:
            stream.write(str(error) + "\n")
            code, status = None, "launch_failed"
    result = {"status": status, "exitCode": code, "seconds": round(time.monotonic() - started, 3),
            "timeoutSeconds": timeout, "deadlineAtUTC": deadline.isoformat(),
            "log": str(log.relative_to(ROOT))}
    if cleanup is not None:
        result["timeoutCleanup"] = cleanup
    return result


def input_snapshot(selected):
    paths = sources() + resources() + decoder_inputs(ROOT) + [ROOT / f"Tests/{name}.swift" for name in selected]
    paths += [ROOT / "scripts/run_qa.py", ROOT / "scripts/test.sh", ROOT / "scripts/project_inventory.py",
              ROOT / "scripts/check_architecture.py", ROOT / "scripts/swift_source_scan.py",
              ROOT / "Resources/Info.plist", ROOT / "Resources/DaBin.entitlements"]
    if "LocalImageSearchTests" in selected:
        paths += sorted(path for path in (ROOT / "Tests/Fixtures/TinyCLIP").rglob("*") if path.is_file())
    if "DomainTests" in selected:
        paths.append(ROOT / "Handoff/implementation/search-cases.json")
    if "ReMarkableLibraryTests" in selected:
        # Real upstream notebook fixtures qualify the decoder in addition to
        # generated wire-layout examples. Bind their bytes and provenance to
        # this run so edited/new fixtures cannot inherit an earlier verdict.
        paths += sorted(path for path in (ROOT / "Tests/Fixtures/ReMarkable").rglob("*") if path.is_file())
    if "UpdateConfigurationTests" in selected:
        # This suite reads release configuration/source text and executes the
        # staging helper. Keep parent-repository inputs explicit and relative;
        # missing, changed or newly supplied files must invalidate the report.
        paths += [ROOT / name for name in (
            "Resources/Info.plist", "DaBin.xcodeproj/project.pbxproj",
            "Config/AppStoreSigning.json", "Sources/DaBin/SoftwareUpdateService.swift",
            "Sources/DaBin/UpdateHandoff.swift", "scripts/build_app.py",
            "scripts/archive_app_store.sh", "scripts/app_store_archive_location.py",
            "scripts/app_store_preflight.py", "UpdateTools/package_update.py",
            "scripts/stage_release_assets.py", "UpdateTools/DaBinUpdater.swift",
            "Resources/PrivacyPolicy.md", "../.github/workflows/stable-latest-downloads.yml",
            "../docs/RELEASING.md", "../README.md",
        )]
    return {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else "MISSING"
            for path in sorted(set(paths))}


def native_receipt_complete(receipt, minimum_checks=1):
    return (isinstance(receipt, dict) and receipt.get("passed") is True
            and type(receipt.get("checks")) is int and receipt["checks"] >= minimum_checks)


def verify_native_completion(suite, output):
    marker = NATIVE_COMPLETION_MARKERS.get(suite["name"])
    if marker is None:
        return
    suite["completionVerified"] = marker in output.splitlines()
    if suite["status"] == "passed" and not suite["completionVerified"]:
        suite["status"] = "missing_completion"
        suite["failureReason"] = "Native test exited without finishing every fixture and cleanup"


NATIVE_KEYBOARD_APPS = {
    "SearchWindowTests": ("Search", "DABIN_SEARCH_QA_DIR", "../docs/qa/global-date-search-2026-10-03"),
    "HeaderInteractionTests": ("Header", "DABIN_HEADER_QA_DIR", "build/qa/inbox-calendar"),
    "WorkspaceInputTests": ("Workspace Input", "DABIN_WORKSPACE_INPUT_QA_OUTPUT", "build/qa/workspace-input"),
    "PreviewZoomOwnershipTests": ("Preview Ownership", "DABIN_PREVIEW_OWNERSHIP_QA_OUTPUT", "build/qa/preview-ownership"),
    "ProjectSelectionKeyboardTests": ("Project Selection", "DABIN_PROJECT_SELECTION_QA_OUTPUT", "build/qa/project-selection-keyboard"),
    "ProjectManagementInteractionTests": ("Project Management", "DABIN_PROJECT_MANAGEMENT_QA_OUTPUT", "build/qa"),
}


def search_window_operation(executable, library, log, timeout, suite="SearchWindowTests", fixture_root=None):
    """Give native keyboard QA a Launch Services identity and a real app event loop.

    `open` does not forward the child's exit status. Require the test's unique
    result sentinel as well, so a crash or incomplete run cannot report success.
    """
    is_workspace_input = suite == "WorkspaceInputTests"
    is_preview_ownership = suite == "PreviewZoomOwnershipTests"
    is_project_selection = suite == "ProjectSelectionKeyboardTests"
    label, evidence_env, evidence_path = NATIVE_KEYBOARD_APPS[suite]
    identifier = label.replace(" ", "").lower()
    with tempfile.TemporaryDirectory(prefix=f"dabin-{identifier}-qa-",
                                     dir=fixture_root["path"] if fixture_root else None) as staging:
        stage = Path(staging)
        app = stage / f"DaBin {label} QA.app"
        binary = app / f"Contents/MacOS/DaBin{label.replace(' ', '')}QA"
        asset_directory = app / "Contents/Resources"
        frameworks = app / "Contents/Frameworks"
        binary.parent.mkdir(parents=True)
        asset_directory.mkdir()
        frameworks.mkdir()
        shutil.copy2(executable, binary)
        bundled_library = frameworks / library.name
        shutil.copyfile(library, bundled_library)
        # A Launch Services child has its own Documents privacy context. Keep
        # its code and runtime output inside the temporary fixture bundle/root,
        # rather than asking dyld to open a module in the user's Documents.
        subprocess.run(["install_name_tool", "-rpath", str(library.parent),
                        "@executable_path/../Frameworks", str(binary)], check=True)
        for resource in resources():
            shutil.copyfile(resource, asset_directory / resource.name)
        info = {"CFBundleIdentifier": f"com.dabin.qa.{identifier}window", "CFBundleName": f"DaBin {label} QA",
                "CFBundleExecutable": binary.name, "CFBundlePackageType": "APPL", "CFBundleVersion": "1",
                "NSPrincipalClass": "DaBinPreviewOwnershipApplication" if is_preview_ownership else "NSApplication",
                "NSHighResolutionCapable": True}
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        subprocess.run(["codesign", "--force", "--sign", "-", str(bundled_library)], check=True)
        subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True)
        sentinel = stage / "result.json"
        stdout, stderr = stage / "stdout.log", stage / "stderr.log"
        evidence = os.environ.get(evidence_env, str((ROOT / evidence_path).resolve()))
        fixture_evidence = stage / "evidence"
        arguments = ["/usr/bin/open", "-n", "-W", "--stdout", stdout, "--stderr", stderr,
                     "--env", f"DABIN_QA_RESULT_PATH={sentinel}", "--env", f"{evidence_env}={fixture_evidence}"]
        if suite == "SearchWindowTests" and os.environ.get("DABIN_SEARCH_QA_SKIP_KEYBOARD") == "1":
            arguments += ["--env", "DABIN_SEARCH_QA_SKIP_KEYBOARD=1"]
        if fixture_root:
            arguments += ["--env", FIXTURE_ROOT_ENV + "=" + fixture_root["path"]]
        arguments.append(app)
        result = operation(arguments, log, timeout)
        if result["status"] == "timed_out":
            # `open -W` is only a launcher; a timeout must also stop this exact
            # owned fixture before its temporary bundle is removed.
            rows = subprocess.check_output(["/bin/ps", "-axo", "pid=,uid=,comm="], text=True).splitlines()
            for row in rows:
                values = row.strip().split(None, 2)
                if len(values) == 3 and int(values[1]) == os.getuid() and values[2] == str(binary):
                    try:
                        os.kill(int(values[0]), signal.SIGTERM)
                    except ProcessLookupError:
                        pass
        if fixture_evidence.is_dir():
            shutil.copytree(fixture_evidence, evidence, dirs_exist_ok=True)
        output = log.read_text()
        output += stdout.read_text(errors="replace") if stdout.exists() else ""
        output += stderr.read_text(errors="replace") if stderr.exists() else ""
        try:
            completion = json.loads(sentinel.read_text())
        except (OSError, ValueError):
            completion = {"passed": False, "error": "The native test app did not write its completion receipt."}
        # The selector suite must finish all four native card flows; an early
        # success sentinel cannot replace its 61 checks plus final count guard.
        receipt_complete = native_receipt_complete(completion, minimum_checks=62 if is_project_selection else 1)
        if is_workspace_input or is_preview_ownership or is_project_selection or suite == "ProjectManagementInteractionTests":
            receipt_complete = (receipt_complete and completion.get("suite") == suite
                                and type(completion.get("pid")) is int and completion["pid"] > 0)
        if result["status"] == "passed" and not receipt_complete:
            result.update(status="failed", exitCode=1)
            reason = completion.get("error", "Incomplete test run") if isinstance(completion, dict) else "Malformed completion receipt"
            output += f"\nNative {label} QA failed: {reason}\n"
        result["launchMethod"] = "temporary_app_bundle"
        result["completion"] = completion
        log.write_text(output)
        return result


def reported_summary(output, status):
    """Describe the final result without deciding process/completion status.

    A progress fixture may be named "failed local video". Only explicit result
    syntax belongs in the summary; raw output remains in the suite log.
    """
    lines = output.splitlines()
    if status != "passed":
        return next((line for line in reversed(lines)
                     if re.search(r"(?:^FAIL(?:ED)?(?:[: ]|$)|\bfailed:)", line)), "")
    return next((line for line in reversed(lines)
                 if re.search(r"(?:^PASS(?:[: ]|$)|\bQA passed\b|\bchecks? passed\b|^Preview reading profile: \d+ checks\b)", line)), "")


def cache_valid(stamp, outputs, inputs):
    try:
        saved = json.loads(stamp.read_text())
        return saved["inputs"] == inputs and saved["outputs"] == {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in outputs}
    except (OSError, KeyError, ValueError):
        return False


def cache_save(stamp, outputs, inputs):
    stamp.write_text(json.dumps({"inputs": inputs, "outputs": {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in outputs}}, sort_keys=True))


def compilation_conditions(distribution, configuration):
    if distribution not in ("direct", "app-store") or configuration not in ("Release", "Debug"):
        raise ValueError("Unsupported QA distribution or configuration")
    result = ["DABIN_DIRECT_UPDATES"] if distribution == "direct" else []
    if configuration == "Debug":
        result.append("DEBUG")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--storage-only", action="store_true", help="Run all non-focus suites, including isolated lifecycle integration")
    parser.add_argument("--bubble-theme", action="store_true",
                        help="Use Bubble by default in direct-channel QA boards and standalone views")
    parser.add_argument("--configuration", choices=["Release", "Debug"], default="Release")
    parser.add_argument("--distribution", choices=["direct", "app-store"], default="direct",
                        help="Compile production and tests for this channel; app-store does not sign or verify sandbox runtime")
    parser.add_argument("--only", action="append", choices=NONFOCUS + WINDOW, help="Run named suite(s); report is explicitly partial")
    parser.add_argument("--timeout", type=int, default=180, help="Seconds allowed per executable")
    parser.add_argument("--compile-timeout", type=int, default=300,
                        help="Seconds allowed for each module/test compilation; does not change executable or performance limits")
    parser.add_argument("--report-output", type=Path,
                        help="Also write this invocation's JSON report to a new file in an existing directory")
    parser.add_argument("--fixture-root", type=Path,
                        help="Create a new private direct child of /private/tmp; only copied test wrappers use it")
    parser.add_argument("--list", action="store_true")
    args = parser.parse_args()
    if args.list:
        print("\n".join(NONFOCUS + WINDOW)); return 0
    if args.bubble_theme and args.distribution != "direct":
        parser.error("The Bubble theme is available in local direct builds only")
    if args.timeout <= 0:
        parser.error("--timeout must be positive")
    if args.compile_timeout <= 0:
        parser.error("--compile-timeout must be positive")
    if args.only and args.storage_only:
        parser.error("Choose --only or --storage-only, not both")
    if args.report_output:
        if args.report_output.is_symlink():
            parser.error("--report-output refuses a symbolic link")
        args.report_output = args.report_output.resolve()
        if args.report_output.exists() or args.report_output.is_symlink() or not args.report_output.parent.is_dir():
            parser.error("--report-output requires a new file in an existing directory")
    fixture_root = None
    if args.fixture_root:
        try:
            fixture_root = create_fixture_root(args.fixture_root)
        except (OSError, ValueError) as error:
            parser.error(str(error))
    os.chdir(ROOT)
    selected = args.only or (NONFOCUS if args.storage_only else NONFOCUS + WINDOW)
    selected = list(dict.fromkeys(selected))
    started = datetime.datetime.now(datetime.timezone.utc)
    runs_root = ROOT / "build/qa/runs"
    runs_root.mkdir(parents=True, exist_ok=True)
    run_dir = Path(tempfile.mkdtemp(dir=runs_root,
        prefix=started.strftime("%Y%m%dT%H%M%S%fZ") + "-" + args.distribution + "-"))
    inputs = input_snapshot(selected)
    initial_fingerprint = fingerprint(inputs)
    compiler = capture(["xcrun", "swiftc", "--version"])
    sdk_version = capture(["xcrun", "--sdk", "macosx", "--show-sdk-version"])
    definitions = compilation_conditions(args.distribution, args.configuration)
    if args.bubble_theme:
        definitions.append("DABIN_BUBBLE_QA")
    report = {"schemaVersion": 1, "startedAtUTC": started.isoformat(),
              "configuration": args.configuration, "target": TARGET,
              "distribution": args.distribution, "compileDefinitions": definitions,
              "compilationTimeoutSeconds": args.compile_timeout, "executableTimeoutSeconds": args.timeout,
              "runtimeScope": "Native test executables; no distribution signing, sandbox entitlement enforcement, installer, or App Store validation.",
              "coverage": "selected_suites" if args.only else "non_focus_suites" if args.storage_only else "full_registered_suite",
              "sourceFingerprint": initial_fingerprint, "inputs": inputs,
              "swiftVersion": compiler, "sdkVersion": sdk_version,
              "os": capture(["sw_vers"]), "architecture": platform.machine(),
              "guiSessionRequirement": "Window suites require an unlocked, logged-in macOS session; focus failures remain failures.",
              "defaultWorkspaceStyle": "bubble" if args.bubble_theme else "orbit",
              "fixtureRoot": fixture_root,
              "fixtureScope": "Copied test-wrapper temporary roots only; not default product storage/resource qualification"
                  if fixture_root else "Unmodified Foundation temporary-directory behavior",
              "requestedSuiteNames": selected, "status": "running", "suites": []}
    checkpoint_report(report, run_dir, args.report_output, initial=True)
    architecture = inspect_architecture(ROOT)
    architecture_path = run_dir / "architecture.json"
    architecture_path.write_text(json.dumps(architecture, indent=2) + "\n")
    report["architectureGuard"] = {"status": architecture["status"],
        "findings": architecture["findings"], "sourceFingerprint": architecture["sourceFingerprint"],
        "report": str(architecture_path.relative_to(ROOT))}
    checkpoint_report(report, run_dir, args.report_output)
    module_inputs = {"sources": hashes(sources(False)), "decoder": hashes(decoder_inputs(ROOT)), "compiler": compiler,
                     "sdk": sdk_version, "target": TARGET, "configuration": args.configuration,
                     "distribution": args.distribution, "compileDefinitions": definitions,
                     "runner": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
                     "inventory": hashlib.sha256((ROOT / "scripts/project_inventory.py").read_bytes()).hexdigest(),
                     "architectureGuard": {name: hashlib.sha256((ROOT / "scripts" / name).read_bytes()).hexdigest()
                                           for name in ("check_architecture.py", "swift_source_scan.py")}}
    cache = ROOT / "build/qa-cache" / (args.distribution + "-" + fingerprint(module_inputs))
    cache.mkdir(parents=True, exist_ok=True)
    (ROOT / "build/ModuleCache").mkdir(exist_ok=True)
    # Native QA clients that import the test module need its Clang module on their -I path.
    for header in (ROOT / "ThirdParty/Zstandard/include/DaBinZstd").glob("*"):
        target = cache / "DaBinZstd" / header.name
        target.parent.mkdir(exist_ok=True)
        if not target.is_file() or target.read_bytes() != header.read_bytes():
            with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as temp:
                temp.write(header.read_bytes())
            os.replace(temp.name, target)
    library = cache / f"lib{MODULE}.dylib"
    module = cache / f"{MODULE}.swiftmodule"
    cache_stamp = cache / "module-ready.json"
    optimization = ["-O", "-whole-module-optimization"] if args.configuration == "Release" else ["-Onone"]
    definition_flags = [flag for value in definitions for flag in ("-D", value)]
    common = ["xcrun", "swiftc", "-swift-version", "5", "-target", TARGET,
              "-module-cache-path", ROOT / "build/ModuleCache", "-I", cache, "-warnings-as-errors",
              "-framework", "AVKit",
              *definition_flags, "-parse-as-library", *optimization]
    if architecture["status"] != "passed":
        module_result = {"status": "blocked_by_architecture_failure", "cached": False, "seconds": 0,
                         "log": str(architecture_path.relative_to(ROOT))}
    elif cache_valid(cache_stamp, [library, module], module_inputs):
        module_result = {"status": "passed", "cached": True, "seconds": 0}
    else:
        print(f"Compiling {args.distribution} {args.configuration} test module ({len(sources(False))} production sources)…", flush=True)
        decoder_object = run_dir / "zstddeclib.o"
        module_result = operation(decoder_compile_command(ROOT, decoder_object), run_dir / "decoder-compile.log", args.compile_timeout)
        if module_result["status"] == "passed":
            module_result = operation([*common, "-emit-library", "-emit-module", "-enable-testing",
                                       "-module-name", MODULE, "-emit-module-path", module,
                                       "-Xlinker", "-install_name", "-Xlinker", f"@rpath/lib{MODULE}.dylib",
                                       *sources(False), decoder_object, "-o", library], run_dir / "production-module.log", args.compile_timeout)
        module_result["cached"] = False
        if module_result["status"] == "passed":
            if input_snapshot(selected) == inputs:
                cache_save(cache_stamp, [library, module], module_inputs)
            else:
                module_result["status"] = "invalidated_by_source_changes"
    module_result["timeoutSeconds"] = args.compile_timeout
    report["productionModule"] = module_result
    checkpoint_report(report, run_dir, args.report_output)
    for name in NONFOCUS + WINDOW:
        if name not in selected:
            report["suites"].append({"name": name, "status": "not_requested"})
            continue
        suite = {"name": name, "requiresWindowFocus": name in WINDOW}
        if module_result["status"] != "passed":
            architecture_failed = module_result["status"] == "blocked_by_architecture_failure"
            suite["status"] = "blocked_by_architecture_failure" if architecture_failed else "blocked_by_compile_failure"
            report["suites"].append(suite)
            reason = "architecture ownership contract failed" if architecture_failed else "production module did not compile"
            print(f"BLOCKED {name}: {reason}", flush=True)
            checkpoint_report(report, run_dir, args.report_output)
            continue
        test = ROOT / f"Tests/{name}.swift"
        if not test.is_file():
            suite["status"] = "missing_test_source"
            report["suites"].append(suite)
            print(f"FAILED {name}: missing test source", flush=True)
            checkpoint_report(report, run_dir, args.report_output)
            continue
        test_hash = hashlib.sha256(test.read_bytes()).hexdigest()
        wrapper_source, wrapper_identity = test_wrapper(test.read_text(), fixture_root)
        test_dir = cache / test_cache_name(name, test_hash, wrapper_identity)
        test_dir.mkdir(exist_ok=True)
        executable = test_dir / name
        wrapper = test_dir / f"{name}.swift"
        # @testable retains internal access without editing the source tests.
        wrapper.write_text(wrapper_source)
        suite["fixtureAdapter"] = dict(wrapper_identity)
        for resource in resources():
            shutil.copyfile(resource, test_dir / resource.name)
        test_stamp = test_dir / "executable-ready.json"
        test_inputs = {"testSHA256": test_hash, "production": module_inputs, "wrapper": wrapper_identity}
        if cache_valid(test_stamp, [executable], test_inputs):
            compiled = {"status": "passed", "cached": True, "seconds": 0}
        else:
            compiled = operation([*common, "-I", cache, "-L", cache, f"-l{MODULE}",
                                  "-Xlinker", "-rpath", "-Xlinker", cache,
                                  wrapper, "-o", executable], run_dir / f"{name}-compile.log", args.compile_timeout)
            compiled["cached"] = False
            if compiled["status"] == "passed":
                cache_save(test_stamp, [executable], test_inputs)
            else:
                executable.unlink(missing_ok=True)
                test_stamp.unlink(missing_ok=True)
        compiled["timeoutSeconds"] = args.compile_timeout
        suite["compile"] = compiled
        if compiled["status"] != "passed":
            suite["status"] = "compile_failed"
        else:
            arguments = [executable]
            if name == "DomainTests": arguments.append(ROOT / "Handoff/implementation/search-cases.json")
            if name == "ReMarkableLibraryTests": arguments.append(ROOT / "Tests/Fixtures/ReMarkable")
            if name == "LocalImageSearchTests": arguments.append(ROOT / "Tests/Fixtures/TinyCLIP")
            if fixture_root:
                verify_fixture_root(fixture_root)
            environment = {**os.environ, FIXTURE_ROOT_ENV: fixture_root["path"]} if fixture_root else None
            log = run_dir / f"{name}.log"
            if name in NATIVE_KEYBOARD_APPS:
                result = search_window_operation(executable, library, log, args.timeout,
                                                 suite=name, fixture_root=fixture_root)
            elif fixture_root:
                result = operation(arguments, log, args.timeout, environment=environment)
            else:
                result = operation(arguments, log, args.timeout)
            suite.update(result)
            output = (ROOT / result["log"]).read_text(errors="replace")
            verify_native_completion(suite, output)
            verify_fixture_receipt(suite, output, fixture_root)
            suite["reportedSummary"] = reported_summary(output, suite["status"])
        report["suites"].append(suite)
        checkpoint_report(report, run_dir, args.report_output)
        print(f"{suite['status'].upper()} {name}" + (": " + suite["reportedSummary"] if suite.get("reportedSummary") else ""), flush=True)
    current = input_snapshot(selected)
    report["sourceChangedDuringRun"] = current != inputs
    requested = [suite for suite in report["suites"] if suite["status"] != "not_requested"]
    report["passedSuites"] = sum(suite["status"] == "passed" for suite in requested)
    report["failedSuites"] = len(requested) - report["passedSuites"]
    report["finishedAtUTC"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
    report["status"] = "invalidated_by_source_changes" if current != inputs else "failed" if report["failedSuites"] else "passed"
    checkpoint_report(report, run_dir, args.report_output)
    print(f"QA {args.distribution} {report['status']}: {report['passedSuites']}/{len(requested)} requested suites passed. Report: {run_dir / 'report.json'}", flush=True)
    return 0 if report["status"] == "passed" else 1

if __name__ == "__main__":
    raise SystemExit(main())
