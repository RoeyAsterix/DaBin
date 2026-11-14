# DaBin module and debugging guide

This guide describes the current source, including the shared bounded metadata
reader. Paths below are relative to the repository root.
Nothing in this guide is a new test result or an App Store qualification.

## Current behavior and evidence

For project-manager keyboard regressions, run `python3 native/scripts/run_qa.py --only ProjectManagementInteractionTests --configuration Release --bubble-theme` from the repository root. The runner launches a temporary native app and verifies its completion receipt. The fixture opens Manage repeatedly in the same 400-point Tasks window and queues one Escape with the **Find a project** editor focused. An outgoing form in `DaBinMenuPresentation.swift` can stay mounted until its animation ends. Its keyboard monitor checks whether that presentation is still open before consuming the event. The fixture saves screenshots to `native/build/qa`.

Build 181 went to internal TestFlight with the fixes from the November 14 usability run. The release record lists the source hashes, Store configuration, and checks for Classic and Bubble. Sustained zoom on a 5,000-item archive still exceeded the 33 ms target. [Build 181 release record](../docs/qa/testflight-181/README.md) · [Local usability and durability results](../docs/qa/usability-2026-11-14/REPORT.md) · [Previous TestFlight release](../docs/qa/testflight-180-final/README.md)

The November 12 records cover build 173's viewport repair and the earlier TestFlight delivery. [Build 173 installation receipt](../docs/qa/full-qa-172-2026-11-12/installed-173.json) · [Build 172 feature regressions](../docs/qa/workspace-172-2026-11-12/REPORT.md) · [Build 172 TestFlight receipt](../docs/qa/testflight-172-2026-11-12/release-status.json)

For comments, trace the card’s detail-focus request through `CaptureDetailPanels.swift` into the mounted native editor before dispatching input. The task comments fixture checks pointer Post, Command-Return, disk reload and failed-save retention. For the timer, `DetailScreen.swift` uses one `BuddyActionFlow` header subtree so resizing preserves the `TaskFocusControls` popover and its unsaved duration. `RedesignInteractionTests` requires its explicit completion marker.

## Historical build 157 repair boundaries

The source candidate at this checkpoint was **0.4.101 (157)**. Use the [repair report](../docs/qa/repair-157-2026-11-03/REPORT.txt) for changing validation and delivery status; this guide is not a pass receipt.

For drag failures, start at `NativeContentDrag.swift`: pending press/click replay is distinct from weak native-session ownership. AppKit may dispatch before `willBegin`; unregistering all card views must not release an existing native session. A route-return or pasteboard assertion does not prove a physical receiver accepted a drop. For project Select All, inspect the focused row's responder path and `SearchInputTests` native Edit-menu regression before adding a global key handler.

For document zoom, start at `CaptureExtendedCanvas.swift` and `CaptureZoom.swift`: Quick Look keeps logical bounds while its outer scroll view magnifies; published pan is in physical viewport units. Owner/item changes invalidate deferred geometry. Compare actual live glyphs and selected text/ranges separately from cached snapshots. For continuous workspace/preview frames, trace `WorkspaceZoom.swift`, `CornerController.swift` and host layout; final frame ownership, queued-frame cancellation and unchanged timing limits are separate assertions. `SearchTextIndex.swift` and `ProjectFileArchive.swift` own the bounded search/projection reuse paths.

Warnings remain evidence: the public SwiftUI-only probe reproduced List reentrancy, and private AppKit pasteboards reproduced sandbox-extension warnings with exact file reads. Neither attributes every DaBin warning. The original range truncation remains open despite complete membership/order checks; preserve the fixture and log before attempting a fix or suppression.

## Responsibility map

| Area | Start here | Responsibility and boundary |
| --- | --- | --- |
| macOS lifecycle | `native/Sources/DaBin/DaBinMain.swift`, `AppDelegate.swift` | Start the AppKit session, show launch errors, decide whether quitting can discard unsaved work. |
| Composition and lifetime | `ApplicationCoordinator.swift` | Construct one archive/state/service graph, connect callbacks, start and stop observers, tasks, panels and background services. Views do not construct storage. |
| UI intent and navigation | `AppState.swift`, `BoardView.swift`, `NavigationHistory.swift` | Translate actions into stores/services; preserve return context, draft ownership, search scope and selection. |
| Native window behavior | `CornerController.swift`, `CaptureExtendedWindow.swift` | AppKit panels, display placement, expansion/restoration and event ownership. Reproduce physical display/input issues on a device. |
| Capture persistence | `CaptureStore.swift`, `CaptureRepository.swift` | The store coordinates captures, imports, removals and user-visible state; the repository owns atomic Core Data payload saves and rollback. |
| File ownership and derivatives | `OriginalFileStorage.swift`, `DailyArchive.swift`, `ProjectFileArchive.swift` | Validate/verify originals and paths; produce replaceable archive projections while preserving local edits. A readable generated sidecar is not the database commit. |
| Workspace and drafts | `WorkspaceStore.swift`, `DraftArchive.swift`, `CaptureDrafts.swift` | Saved organization/notes, complete pending note edits, recovery envelopes and three-way draft reconciliation. |
| Coordinated recovery | `ManagementTransaction.swift`, `ArchiveBackup.swift` | Coordinate workspace JSON with atomic metadata changes, preserve receipts across interruption, verify backup contents and refuse ambiguous replacements. |
| Bounded metadata reads | `LocalMetadataReader.swift` | Open one regular descriptor, reject size before buffering, bound growth, and verify descriptor/path identity and timestamps. Callers own size budgets and error wording. |
| Clipboard retention | `ClipboardRetentionService.swift` | Load opt-in cleanup settings through the bounded reader; reject unreadable settings without enabling cleanup or overwriting the original. Recheck protected work before recoverable trash. |
| Card preview presentation | `CaptureCardPreview.swift`, `ProjectWorkspaceCard.swift` | Share ready/loading/excerpt/unavailable media states. Put filename fallback in the unavailable state while retaining separate authored titles and accessible identity. |
| Calendar styling and date editing | `CalendarControls.swift`, `ProjectDatePicker.swift`, `TimelineCalendarPicker.swift` | Shared theme, month navigation and selected/today/activity states; date replacement preserves local hour/minute/second while respecting the calendar. |
| Workspace opening dimensions | `SettingsWorkspaceSize.swift`, `CornerController.swift` | Appearance edits a window-sizing protocol. The native controller owns display fitting and persisted default dimensions separately from the last manual resize. |
| Project preview/open actions | `ProjectWorkspaceView.swift`, `ExplorerItems.swift` | Selection, inline inspector preview, double-click detail navigation and drag ownership remain independent. Compact presentation retains its opening behavior. |
| Voice capture and recovery | `VoiceAudioRecorder.swift`, `VoiceRecordingCoordinator.swift`, `VoiceCaptionMetadata.swift` | Mac audio/microphone capture, recording state, bounded stop/save, dated audio originals and interrupted-session recovery. |
| Local speech processing | `VoiceTranscriptionService.swift`, `VoiceTranscriptionController.swift`, `native/VoiceTools/Sources/DaBinVoiceHelper/` | One helper job per operation, opt-in pinned model downloads, local inference, cancellation and saved transcript/speaker metadata. |
| Saved task page | `TaskDetailContent.swift`, `TaskTitleField.swift`, `TaskOptionalDetails.swift`, `TaskAttachmentPreview.swift` | One outer task scroll; draft-backed title and options; retained hidden editor/Undo state; a separately owned full-screen image/PDF reader. |
| Rich notes and RTF admission | `RichNoteDocument.swift`, `RichNoteEditor.swift`, `ScratchpadView.swift` | Shared formatting-only RTF preflight before AppKit decoding; caller-specific encoded limits; separate note text/attachment budgets; native text storage, undo and save/export UI. Clipboard capture preserves rejected RTF-only originals, and indexing leaves them unindexed. Native-published plain text keeps its existing priority. |
| Preview and text indexing | `PreviewService.swift`, `PreviewRequest.swift`, `ContentIndexService.swift` | Cancellable derived work, token/generation admission and local extracted text. A delayed result must not change a deleted capture or authored task title. |
| Search | `Domain.swift` (`CaptureSearch`), `SearchTextIndex.swift`, `SearchTextCache.swift`, `SearchDateBoard.swift` | Exact matching/ranking, bounded normalized backing, date grouping and fallback rebuilds. Cache eviction cannot remove a hit. |
| Reading and zoom | `CaptureExtendedCanvas.swift`, `CaptureTextReader.swift`, `CaptureZoom.swift`, `CaptureImageResolution.swift`, `CaptureImageViewport.swift`, `CaptureImageRegion.swift`, `WorkspaceZoom*.swift` | The canvas chooses media; the native reader owns text layout, selection, anchors and teardown. The zoom model owns preview scale. Image resolution/regions, workspace scale, gesture ownership and scroll restoration have separate owners. |
| Robot presentation | `RobotCharacterView.swift`, `RobotView.swift`, `RobotProjectSignView.swift`, robot presenters | Shared artwork and animation/presentation state. Keep persistence and capture permission policy in their owners. |

Except for the first row, Swift filenames in the table are under
`native/Sources/DaBin/`. `AppState`, `CaptureStore` and `CornerController` remain
large coordinators; artwork can also be lengthy. These boundaries do not claim
that every file is small. Prefer extracting a coherent policy or I/O primitive
when a concrete bug needs it, rather than moving unrelated methods during a QA
freeze.

## Follow one operation

**Launch:** `DaBinMain` → `AppDelegate.applicationDidFinishLaunching` →
`ApplicationCoordinator.init` → `CaptureStore.init`. The store establishes a
private root, loads the repository and resolves any pending management receipt
before a later `WorkspaceStore` can observe a half-published organization change.
It then recovers removals/imports. `ApplicationCoordinator.start` installs UI and
services, shows the board when requested, and schedules bounded derivative and
archive-repair slices. If construction throws, the delegate shows an archive
error and leaves saved files in place.

**Normal text/task save:** `AppState.saveNewNote` / `saveNewTask` → store
`createNote` / `createTask` → `persist` → `CaptureRepository.saveSnapshots` →
atomic `context.save`. Committed metadata is published before the capture is
presented as saved. Generated daily/project projections follow the durable
metadata; a projection failure is a repair warning, not authority to delete the
saved capture.

**File receive:** `InputService` / explicit import → `CaptureStore.importFile`
or `importData` → `importOriginal`. Follow `ImportJournal.phase`, the staging
copy and verified managed original before the metadata commit. The checkpoints
are `beforeCopy`, `afterCopy`, `afterMove`, `beforeMetadataSave`,
`afterMetadataSave`. A throw after the commit must not compensate an original
that now belongs to durable metadata. `recoverInterruptedImports` owns retry or
safe preservation on next launch.

**Saved task reading/editing:** `DetailScreen` → `TaskDetailContent` →
`CaptureTitleField` / existing draft-backed controls → `AppState.saveDetail`.
`CaptureCardPreviewPolicy.primaryReadingCapture` chooses the retained source;
it does not replace the parent task or duplicate its attachment. Check
`draft.taskDetailExpandedSections`, `state.detailFocus` and the native
`workspaceZoomItem` markers when a section or reading position fails to return.
Task comments use `CaptureDetailPanels.inlineComments`: the saved thread stays
below the source content while Add/Continue reveals its composer. Close keeps
the native editor mounted, preserves its draft and leaves deletion Undo visible;
inactive editor regions must release native focus. Other optional sections use
`preservesContent`. The full-screen button goes
through `TaskMediaFullScreenPresenter.show`, validated file resolution and the
reader's loading/error state. Its `windowWillClose` owns content/observer cleanup,
while the task's scroll and draft remain mounted underneath.
The same presentation serves captures opened from Tasks. Check `capture.isTask`
before interpreting a readonly follow-up heading as a failed task editor:
`completeFollowUp` clears its reminder, and viewing it must not create a task.

**Note typing/autosave:** native `RichNoteTextView` →
`RichNoteEditorSession.textDidChange` → `RichNoteDocument.encode` →
`WorkspaceStore.stageScratchpad`. The store owns the complete text/RTFD edit
immediately, then coalesces the disk save by 350 ms. `flushPendingScratchpads` →
`commitScratchpads` → `save` → atomic workspace write. Only a successful write
clears matching pending entries. `AppState.persistDrafts` separately records
recoverable edits. Read-only fallback for rejected saved rich data is deliberate;
PDF/editable export must use strict rich parsing and must not report an incomplete
plain projection as the full note.

**Retention settings:** `ClipboardRetentionService.init` validates the saved
`ClipboardRetention.json` file, reads at most 65,536 bytes through
`LocalMetadataReader`, then decodes its version and period. The same reader also
serves drafts, workspace state, management receipts, backups, and daily/project
archive sidecars; each caller keeps its own byte limit and failure policy.
An unreadable file keeps the period at Never and preserves the settings error;
cleanup and preference writes must not replace the rejected original. The new
exact-limit, one-byte-over, sparse-file and symbolic-link regressions belong to
`ClipboardRetentionTests`. The [17 October campaign](../docs/qa/full-app-qa-2026-10-17/REPORT.txt)
records their qualified source scope; results do not transfer to later inputs.

**Project/card management:** UI intent → `CaptureStore.manageProject` /
`manageCards` → validated plan → `commitManagement` →
`ManagementTransaction.begin`. Watch the prepared journal, workspace exchange,
single metadata commit, commit marker and receipt retirement. During recovery,
the combination of exact metadata bytes, artifact bytes and persisted inodes
decides rollback versus committed cleanup. A directory name or cached display
flag is never filesystem authorization. Backup restore uses the same recovery
boundary for additive changes; it does not replace authored conflicts silently.

**Card preview:** `CaptureCardThumbnail` owns ready, loading, readable-excerpt
and unavailable states. The saved filename belongs to the completed unavailable
fallback; ready media and excerpts keep the content area clear. General capture
media and project workspace cards share this rendering policy instead of adding
an unconditional filename beneath it. Authored task titles remain separate.
When no saved filename exists, the unavailable accessibility group keeps a
fallback identity; when it does exist, that child supplies the filename once.
Presentation regressions and actual native rendering must qualify the changed
source before it is treated as a final release result.

**Preview:** capture arrival / startup derivative slice →
`PreviewService.process` → queue/token → `drain` → native/provider result →
`finish`. Inspect capture identity, token, shutdown state and network generation
before accepting the result. `writeThumbnail` writes a disposable derivative;
`ContentIndexService` separately extracts searchable text. Link contact is off
until enabled and is not required to read the saved original. Large-view loading
continues through `CaptureExtendedCanvas` and the image resolution/region loaders.

**Search:** permanent field in `BoardView` → `AppState.updateGlobalSearch` /
`performSearchCommand` → live query/scope → `searchGroups` → `CaptureSearch.groups`
in `Domain.swift` → capture `SearchTextIndex` and bounded `SearchTextCache`.
`searchScratchpads` adds current workspace notes; `SearchDateBoard` combines
notes/captures without rewriting capture dates. For missing results, first check
scope/project/source/type, the effective project of an attachment's live parent,
the query revision/cache key, then exact matching. For text that cannot be typed,
check field focus and key routing first. A query-only unit test cannot certify
installed text input or permanent field presence on Captions, Day and Week.

**Quit:** `AppDelegate.applicationShouldTerminate` first blocks active archive
operations/removals, handles incoming-content decisions, flushes notes and saves
drafts. An unsaved failure prompts the user. `applicationWillTerminate` persists
drafts and calls coordinator `shutdown`, which cancels startup repair, retention,
services, observers, native panels and update work. Scheduled reminders remain
intentional durable state; shutdown must not erase them.

## Build 151 external accessibility correction

The initial installed smoke produced `DaBin-2026-11-03-104550.ips` while an
external accessibility client read the image detail hierarchy. Its main-thread
stack repeatedly entered SwiftUI `AccessibilityNode.accessibilityLabel` through
AppKit attribute overrides. The correction removes the redundant
`.accessibilityLabel` from the selectable filename in `DetailScreen.originalContent`,
retaining the visible text, selection, identifier and drag behavior. The simpler
Tasks presentation also now covers reminder-only image follow-ups.

The precise original recursion cause is not established by the stack alone.
The corrected source passes its own-process MainActor AX regression and separate
trusted external fictional-image traversal. The exact installed build also
passes read-only image opening, full-screen/Escape return and full AX traversal
with the saved reminder unchanged. A helper without Accessibility trust must
still report that limitation rather than count an empty tree as a pass.
The Comments action can report AX failure after successfully expanding; inspect
the resulting hierarchy and screenshot instead of assuming the status proves no
action occurred. Original crashes, harness failures and pre-smoke receipts are
retained with the separate correction and installation evidence in the
[task-redesign report](../docs/qa/task-redesign-2026-11-03/REPORT.txt).

## Breakpoints and error boundaries

Start with Swift/Error and Objective-C exception breakpoints in Xcode. A thrown
error may be an expected injected failure: examine the corresponding catch and
commit phase before classifying it as an unhandled failure.

| Symptom | Useful breakpoint / state |
| --- | --- |
| Archive will not open | `CaptureStore.init`, `CaptureRepository.load`, `ManagementTransaction.recover`; inspect the original error before the delegate's alert. |
| Typed note not saved | `RichNoteEditorSession.textDidChange`, `WorkspaceStore.commitScratchpads`, `DraftArchive.save`; compare `pendingScratchpadNotes`, saved snapshot and `draftPersistenceError`. |
| Protected rich note | `RichNoteDocument.read`, `preflight`, `validateAttachments`, `pdf`; keep original RTFD and plain projection unchanged on rejection. |
| File unexpectedly refused | `OriginalFileStorage.validateRegularFile`, `verify`, `LocalMetadataReader.read`; inspect type, logical size, descriptor identity and error category without logging contents. |
| Import/removal inconsistency | The appropriate `failureInjector`, import/removal checkpoint, `recoverInterruptedImports`, `recoverPendingRemovals`; inspect metadata commit before cleanup. |
| Project change blocked | `requireManagementReady`, `ManagementTransaction.hasPending`, `validateArtifacts`, `rollbackWorkspace`; preserve unknown/replaced evidence. |
| Preview never resolves or returns after cancellation | `PreviewService.finish`, `PreviewRequest.complete`, `ContentIndexService.finish`; inspect tokens/generations and cancellation ownership. |
| Search empty/slow | `AppState.updateGlobalSearch`, `searchGroups`, `SearchTextIndex.prepared`, cache `value`/`insert`; distinguish cold normalization from repeated query/layout time. |
| Cross-display or zoom failure | Window controller show/restore and event-owner paths, `CaptureZoom` and `WorkspaceZoom`; preserve the exact native event/selection/anchor while observing frame changes. |
| Task position or disclosure lost | `TaskDetailContent.revealFocus`, `CaptureDraft.taskDetailExpandedSections`, `WorkspaceScrollHistory`; verify native marker IDs and distinguish an explicit section request from history restoration. |
| Task comment Undo or focus lost on collapse | `TaskOptionalDetails.preservesContent`, `CaptureDetailPanels.undoCommentRemovalReceipt`, `NavigationEditorRegionView.isActive`; hidden content must remain mounted but not accept input. |
| Task full-screen attachment blank or left open | `TaskMediaFullScreenContent` resolution/PDF validation, `TaskMediaFullScreenPresenter.windowWillClose`; inspect cancellation, owned-file availability and observer teardown without logging file contents. |

`CaptureStore.error` can describe successful metadata with deferred projection or
cleanup. `WorkspaceStore.error` plus pending entries describes an unsaved edit.
`DraftArchive.recoveryError` makes the existing recovery envelope protected;
`AppState.draftPersistenceError` means current edits may still be memory-only.
Record the first underlying error and commit checkpoint, not just the latest
user-facing message. Do not add note text, clipboard data, original filenames or
private archive inventories to shared logs.

## Reproduce one suite

Coordinate with the active QA owner before starting any compiler or native job.
Window suites need an unlocked macOS session. Run one native campaign at a time;
editing its frozen inputs invalidates its result. From the repository's `native`
directory, this runs the isolated draft regression suite:

```sh
python3 -B scripts/run_qa.py --configuration Release --distribution direct --only CommentDraftArchiveTests --timeout 180
```

For the storage patch, run `ArchiveBackupTests`, `CommentDraftArchiveTests`,
`ManagementRecoveryTests`, then their integration suites. Multiple selections
repeat the flag, for example `--only ArchiveBackupTests --only
CommentDraftArchiveTests`. `--distribution app-store` checks that compile-time
channel only; it does not produce an Apple-signed app or enforce the product's
sandbox. The runner's `--list` is the registered suite inventory. The source
inventory and generated Xcode project must include the new helper before testing.
These fixtures use disposable data; do not substitute the user's real archive.
For saved-task changes, select `CaptureDetailNavigationTests` for disclosure,
draft and native scroll restoration; `TaskPlanInteractionTests` for editing and
validation; `DetailPreviewInteractionTests` for inline media and reader lifecycle;
`CardDeletionInteractionTests` for comment deletion/Undo across collapse; and
`CaptureDetailReadabilityTests` for layout. Inspect their actual completion markers
and source-bound results rather than treating this suite list as a passed run.
When selecting `UpdateConfigurationTests`, including a full run, also freeze
`README.md`, `docs/RELEASING.md` and the release workflow. They are real parent
repository inputs in the runner's snapshot; progress prose changes can invalidate
that run even when native code remains unchanged.

## Find evidence and verify its scope

- `native/build/qa/runs/<UTC-run-id>-<distribution>/report.json` records requested
  suites, per-suite compile/runtime results, the initial `sourceFingerprint`,
  frozen `inputs`, source-change guard, configuration and channel. Status
  `running` with pending suite names is not a complete pass.
- The same directory contains `production-module.log`, `<Suite>-compile.log`
  and `<Suite>.log`. Some focus-sensitive fixtures also retain stdout/stderr
  inside their isolated app staging path. Follow paths recorded by that run.
- `native/build/qa/latest-run.json` and `latest-run-<distribution>.json` are
  replaceable convenience pointers, not immutable campaign evidence. The runner
  publishes progress atomically after each suite. Use `--report-output` with a
  new filename in an existing campaign directory for an additional receipt.
- `native/build/qa-cache/<distribution>-<input-fingerprint>/module-ready.json`
  binds the cached production module to its inputs. Test cache entries have
  `executable-ready.json` with the test hash and wrapper identity. A compiled or
  cached executable is not an executed native test pass.
- Render/output paths belong to individual fixtures; inspect the suite log and
  fixture report before choosing an image. Historical date-named QA directories
  can contain preserved earlier source output. Never overwrite a retained
  failure to make a new run look complete.
- Failure-injection checkpoints are enums beside their owners: `ImportCheckpoint`
  in `OriginalFileStorage.swift`, removal checkpoints in `CaptureRemoval.swift`,
  `ManagementCheckpoint` in `ManagementTransaction.swift`, and
  `ArchiveRestoreCheckpoint` in `ArchiveBackup.swift`. Injected throws and owned
  SIGKILL fixtures test distinct boundaries. Preserve both before/after receipts.

Compare the report's frozen production/resources and final source-change guard
with the candidate under discussion. A test-only repair, a later production fix,
a renderer, a default-temp run and a custom-fixture-root run have different scope.
Keep strict timing, hardware/battery, sandbox, signed runtime and App Store
review gates separate from functional assertion counts.

## Why pending data is not disposable

Pending note dictionaries may contain the only full formatted edit after a disk
failure. An old draft envelope can coexist with newer committed metadata and
requires field-aware reconciliation. An import/removal journal or displaced
workspace may be the only evidence of which side of a commit was reached. Unknown
inodes or bytes can belong to an external writer. Do not clear these structures,
delete a receipt, set an error to nil, force a read-only note editable, or replace
the archive with an empty default to unblock a screen. Fix the cause, retry through
the owner, and preserve any explicit user decision to discard edits.

Valid management artifacts are nonempty: encoded receipt JSON; 64-byte digest and
markers; and WorkspaceSnapshot JSON validated before preparation and again before
recovery artifact checks. Optional original workspace absence is represented by
nil rather than empty Data. Therefore the reader's positive-limit
requirement does not reject a valid zero-length artifact. An impossible empty
expected payload remains a fail-closed recovery error, never deletion authority.
Preparation briefly creates empty placeholders inside inactive `Preparing-*`
directories. Those are not active artifacts: publication occurs only after the
receipt, checksum and marker are fully written and synchronized.

## Remaining filesystem responsiveness work

`PreviewService.persist` commits metadata and then calls
`CaptureStore.synchronizeArchive` on the main actor. `ProjectFileArchive` also
validates outside edits, relocates originals and advances recovery receipts; it
cannot safely be wrapped in `Task.detached` over mutable capture objects. The
17 October diagnostic baseline sampled a long kernel rename wait in this path.
The startup repair queue still performs synchronous slices, so delaying a slice
20 ms does not guarantee a frame budget.

A future serialized projection writer needs immutable inputs, revision/identity
admission, failed-write retention and explicit backup/shutdown flush boundaries.
Keep current timing failures visible until an unsampled source-bound run passes
the unchanged budgets. The debugging guide is not a performance waiver.

The 17 October redraw experiment is deferred. `CornerController.swift`,
`WorkspaceZoomPerformanceTests.swift`, `WorkspaceZoomTests.swift` and
`PreviewZoomOwnershipTests.swift` were restored to their verified baseline bytes;
the candidate versions remain preserved outside the repository. No normal-paint
witness ran, and the current candidate contains no redraw optimization from that
experiment. The locked native eligibility failure remains evidence; it is not
classified as a production regression or a passed timing test.

## Companion click routing

For missed island clicks, inspect `CornerController.configureRobotPlacement`,
`updatePointerAcceptance` and `RobotView.requestOpen`. Only the island companion
uses status-bar window level; the workspace and corner companion stay floating.
A supplied reveal pointer must determine input acceptance without being replaced
by a stale global pointer sample. Do not discard a delivered mouse down solely
because its AppKit click count is greater than one. Visibility/presentation owns
duplicate rejection after the workspace opens.

The body has a stable destination, while project/saved-item plates also expose
their rendered hit shape during motion. Never use the hover bounding union as
the exact hit region: it includes transparent gaps and potentially camera space.
Project-sign layout geometry remains separate from presentation-layer geometry.
Saved-item mouse and accessibility activation share a per-presentation latch.
These paths reuse existing monitoring and need no new permission or timer.

Run `RobotWindowTransitionTests`, `RobotDropTests`, `RobotPlacementTests`,
`ProjectRecordingRobotTests`, `AutoCaptureSignRenderTests` and
`AutoCaptureSignPresenterTests`. Own-window event delivery and actual-notch level
checks are useful regressions; they do not replace a physical first click from
another application's desktop, including reveal, retreat and reopen.
