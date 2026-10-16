# Preview-first interface: implementation and QA

Candidate **0.4.76 (131)** implements the [16 October handoff](../../PREVIEW_FIRST_INTERFACE_HANDOFF.md). Implementation, device acceptance and installation are separate states. The installed app remains **0.4.75 (130)**; no installation, push or submission was performed. The two previously approved commits remain local at the user's request.

## Implemented behavior

| Area | Result |
| --- | --- |
| Cards | Shared content-first hierarchy across Captions, Day, Week, Projects, search, tasks and grouped/hourly items; bounded real image/PDF thumbnails and actual text excerpts. Filenames are secondary metadata. |
| Activation | Ordinary card/content activation opens in-app Detail. Selection modifiers, completion, menus and drag affordances retain their own actions. A task's primary content opens its parent task; every attachment remains accessible. |
| Detail | Preview stays mounted above or beside the inspector. Full captured text is selectable and reflows with text zoom. Tasks with text/link attachments show complete source content while management and drafts remain parent-owned. |
| Preview zoom | Per-item reading/zoom state, preview-scoped keyboard/gesture commands, existing controller-owned window expansion and Fit restoration. The preference is “Resize window with zoom.” Workspace commands remain explicit and independent. |
| Gesture ownership | Early document/PDF monitors and panel dispatch share the existing controller's latched owner and exact-event decision. Crossing preview boundaries cannot apply both preview and workspace zoom. No new idle timer or global event monitor is introduced. |
| Failure recovery | Image/PDF failure recovery, preview reload, and video `AVPlayerItem.failed` recovery expose explicit actions. Video controls no longer have a simultaneous content-pan drag. No automatic video playback or new link fetch is added for layout. |
| Navigation | Navigation logos call `openInbox()` and expose “Go to Captions.” Projects retains its chooser and logo. The robot island's open/close behavior is preserved. |
| Filtering/timeline | Unfiltered state remains in the model without a standalone All type control. Toggle/clear changes only type scope. Shared compact Day/Week/date controls retain Today, custom up-to-seven-day Apply/Cancel, history and weekly dates/counts. |
| Structure | Content and attachment decisions live in `CaptureCardPreviewPolicy`; durable preview zoom and temporary frame reference live in `CaptureZoom.swift`. Native rendering remains in the canvas; the window/input controllers own window geometry and gesture admission. |

## Verification status

Final-source compiler/build receipts and suite results are recorded separately in this directory. Do not infer a native execution pass from a compilation receipt.

- [Standalone Release build receipt](reports/build-131-receipt.json): build **0.4.76 (131)**, ARM64/macOS 14 target, final production fingerprint `476eacf3983c4eb653f268f7f5cf491630b27c540a8ba32254460845b09d65bc`. Main app and updater helper built; strict local signature verification passed on a clean copy. Signing was ad hoc; distribution validation remains false. The bundle was not installed or launched.
- [Final focused Release run](reports/final-focused/report.json): **4/4 suites, 335 assertions passed**, unchanged inputs, on the final production source. This covers 47 capture-zoom checks, 68 preview/reading policy and bounded loader checks, 123 history/navigation checks and 97 workspace-zoom checks. These are not native focus/gesture execution acceptance.
- [Native compilation verification](reports/native-compilation-final.json): **56/56 remaining native test executables compile with no warnings**. Their current source hashes and generated wrappers were individually checked against the corresponding compiler results. A targeted actor-annotation repair followed the initial pass; both input guards were unchanged during their runs. These executables were **not launched** by the compilation campaign.
- The earlier `20261016T083902569088Z-direct` checkpoint passed **84/84** Release suites with unchanged inputs, including durability, interrupted saves, backup/restore, bounded search and bounded preview loading. It predates the final monitor/video/text-attachment corrections.
- **112 Python checks** passed: 42 script checks and 70 test-tool checks.
- The earlier native checkpoint passed 13/26 suites. [Navigation evidence](navigation/native-navigation-report.json) includes 1,107 assertions, real synthetic image pixels, first-fold content at narrow/wide widths and a native attachments menu. Those images show that checkpoint; they do not certify later changes.
- Repeated focus-sensitive failures were retained. Computer-use inspection independently reported the Mac locked. No focus requirement, hit target, timing budget or source-change guard was relaxed to manufacture a pass.
- A later broad rerun was interrupted to apply the confirmed frame-restoration correction. It also encountered long filesystem waits in synthetic archive writes: a separate three-write private-tmp probe observed one rename taking 13,659.527 ms and the next two taking 3.862/0.479 ms. The trace and stopped run remain in the local evidence directory. They do not establish preview rendering latency or a final broad-suite pass.

## Pending device acceptance

Run the remaining native suites after unlocking the Mac and keeping the session available. Added fixtures cover early-monitor event order, stable image/PDF anchors, manual movement/resizing, Fit restoration, complete task text attachments and corrupt video recovery. They must execute before being called passed.

The **600-second zoom timing gate remains open**. Build 130 measured steady-state p95 **53.3607 ms** against a **33 ms** budget. The input-to-display budget remains **50 ms**. A new reading profile measures full 128 KiB text, stable selection/reading, native image zoom and real auto-capture arrivals through a private fictional pasteboard. It has not been substituted for the longer existing gate.

Build 130 also measured a **1,117.002 ms cold long-document search** on the synchronous path. This remains a search responsiveness concern and has not been remeasured on build 131. The prior native run emitted 48 `NSTableView` warnings; the pending native run must establish whether those persist. Neither prior result is relabeled as a final-source pass.

The available host is an **Apple M5 Pro, 48 GiB, macOS 26.6.2**. Minimum-supported-Mac performance, physical trackpad behavior, VoiceOver operation, the real Reduce Motion preference, sleep/wake, multiple displays and battery energy remain device checks.

Quick Look offers no public provider completion/error callback. Its native DOCX/RTF rendering must be visibly verified; creating its container is insufficient evidence. Video failure handling observes public `AVPlayerItem.status`; a provider that never leaves `unknown` is not claimed to be timed out.

## Repeatable commands

Run serially from `native`; use an unlocked session for native execution. These commands build or test isolated fixtures; they do not install the app.

```sh
python3 -B -m unittest discover -s scripts -p 'test_*.py'
python3 -B -m unittest discover -s Tests -p 'test_*.py'
python3 -B scripts/run_qa.py --configuration Release --distribution direct --timeout 720
DABIN_ZOOM_PERFORMANCE_SECONDS=600 python3 -B scripts/run_qa.py --configuration Release --distribution direct --timeout 720 --only WorkspaceZoomPerformanceTests
python3 -B scripts/run_qa.py --configuration Release --distribution direct --timeout 180 --only PreviewReadingPerformanceTests
DABIN_SIGNING_IDENTITY=- python3 -B scripts/build_app.py --configuration Release
```

Use the suites' `DABIN_*_QA_OUTPUT` overrides to save current renders outside historical evidence. Restore only historical generated artifacts overwritten by this test campaign, after preserving the new evidence. Capture exclusions stay enabled; no live captures, real clipboard content or private archive inventories belong in published QA artifacts.
