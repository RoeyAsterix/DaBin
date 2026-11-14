# Task drag-and-drop attachments

Local candidate **0.4.105 (161)**, 9 November 2026. This extends the pending voice-caption candidate. Installed build **160** is unchanged: the Mac is locked, so live drag/keyboard qualification and the required local installation gate remain pending.

**Subsequent audit:** the [TestFlight readiness campaign](../testflight-readiness-161-2026-11-09/REPORT.md) found two missing destinations in the actual Projects grid and Week task cards. Both received the shared modifier afterward. The source hashes and passing results below belong to the earlier snapshot; revised-source qualification belongs to that campaign.

## Behavior

- Drop files, images, text, links or existing DaBin captions onto a task card or the open task's content area. Multiple items are supported. The shared target highlights with **Attach to task** while a supported drag is over it.
- The same destination policy serves Tasks, Captions, Projects/Explorer, collections and capture search results. Ordinary capture cards do not become task destinations.
- Dragging an existing independent caption attaches its saved record. It retains its identity, receipt date, original content and bytes; repeating that drop onto the same task is a no-op. An unfiled attachment inherits the task project and its managed file moves into the canonical project folder through the existing archive journal.
- External files are copied into DaBin; their source files remain unchanged. Ordinary Copy/Paste keeps its independent-copy behavior.
- Editable text under the pointer retains native editing/drop behavior. A focused comment/title editor does not prevent attachments from being dropped elsewhere in the task. Modal sheets, busy imports and archive recovery block attachment intake.
- Tasks cannot be nested. A caption already attached to a different task must be detached first. Invalid references produce a failure message instead of importing a duplicate through their public text/file representation.

## Implementation

`TaskAttachmentDropTarget.swift` owns the shared hover feedback, supported types, location checks and SwiftUI drop dispatch. It uses a passive native view to identify editable controls without intercepting clicks. Hover admission is memory-only; it does not scan the archive.

`AppState` routes both native and provider drops to `ExplorerCaptureController`. Native task drops keep the original pasteboard, preserving Finder grants and promised-file receivers. Private capture identities are processed separately from external items. `InputService` skips those marked items while importing the remaining representations through its existing bounded pipeline.

`CaptureStore` validates that the task is current, independent, present and available for management. Async imports validate again at commit, so deleting the target while a promised file arrives cannot create an orphan attachment. Existing transactional save/rollback behavior remains responsible for storage.

## Verification

| Check | Result |
| --- | --- |
| Strict Release production module | 186 sources compiled with warnings as errors |
| Selected native regression suites | **11 passed, 1,317 assertions** |
| New task-drop suite | **69 checks passed** |
| Python build/QA tests | **101 passed** |
| Generated Xcode inventory | Current |
| Current unsigned app packaging | Release app compiled; **56 checks passed** |
| Updated native detail-drop GUI test | Strict Release compile passed; execution pending |
| Actual desktop drag, hover feedback and keyboard interaction | Pending; Mac locked |
| Local installation | Pending; build 160 remains installed |

[final-validation.json](final-validation.json) verifies each passing suite against the current source, resources, runner and that suite's test hashes. Ten suites passed in `regression-02.json`; the corrected task-drop fixture passed in `regression-03.json`, with no production changes between runs. Coverage includes transfer, input, task conversion, project/card management, removal, backup, previews, scoped search and voice-caption storage.

The new checks use private named pasteboards, synthetic images/files and explicit promised-file callbacks. They cover mixed and repeated drops, original bytes/dates, reopen persistence, independent Paste copies, invalid/stale/deleted/nested destinations, bad private identities, save rollback/retry, delayed file delivery after task deletion and pointer-based text-editor protection. They do not read the general clipboard, microphone or system audio.

Two failed reports are retained. `regression-01.json` caught a missing explicit completion label under warnings-as-errors; that was corrected. `regression-02.json` caught a faulty test assumption that an unfiled image's managed path would remain unchanged after inheriting the task project. The corrected test checks its expected canonical relocation, old owned-file removal and preserved identity/content. Private URL pasteboard fixtures log sandbox-extension permission warnings; their exact-byte and persistence assertions pass.

The current unsigned app is recorded in [store-build.json](store-build.json) and [store-preflight.log](store-preflight.log), with unchanged build inputs and fingerprint `ec12dc279d2405af2c8058f1072d002a035c1ab6e3c4a7a90107c6ffe1ea379f`. This is a compile/packaging artifact, not a signed distribution archive or an installed app. Xcode reports only skipped AppIntents metadata extraction because DaBin has no AppIntents dependency.

## Remaining acceptance

On an unlocked desktop, run `DailyCaptureTests`, `TodayTaskCardTests`, `CaptionDragTests`, `SearchInputTests` and the relevant Projects/search card interaction checks. The updated native detail test exercises the real CornerController route, a focused editor, a pointer outside it and an existing capture's identity/date preservation.

The updated `DailyCaptureTests` compiles against the verified Release module with warnings as errors; [gui-test-compile.json](gui-test-compile.json) records this compile-only check. It was not launched, and does not count among the 11 passing runtime suites.

Visually verify a 400pt task and expanded task, hover feedback, multiple incoming items, Finder files, a browser image/promised file, existing captions and search/Projects task cards. Check that title/comments still edit normally and that the attachment survives reopening the task. These are pending checks, not inferred passes from headless tests.

Then use the normal local builder and its fresh Search input gate before installing. No signing, Git push, Apple upload/submission or public-site change is part of this work. Earlier voice, hardware and performance qualifications retain their original scope in the [voice report](../voice-captions-2026-11-09/REPORT.md).
