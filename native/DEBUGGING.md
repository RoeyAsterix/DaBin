# DaBin module and debugging guide

This guide describes source responsibilities and operation traces. Paths below
are relative to the repository root.
Nothing in this guide is a new test result or an App Store qualification.

## Current behavior and evidence

The [architecture completion record](../docs/qa/architecture-finish-2026-11-30/REPORT.md) owns the current frozen-source results and validation/delivery scope. The earlier [30 November modularity review](../docs/qa/modularity-2026-11-30/REPORT.md) records the initial policy extractions and the lifecycle/enforcement findings subsequently addressed by this architecture work.

The [release record](../docs/qa/release-218/REPORT.md) describes delivery of build
**0.4.108 (218)**. Its functional receipts and known failed large-archive zoom
budget belong to that record's frozen source. Before this modularity review, the
working tree already declared **0.4.108 (224)** and contained subsequent changes.
Those changes and this review's edits need their own source-bound evidence;
historical passes do not establish their validation, installation or delivery.

For project-manager keyboard regressions, run `python3 native/scripts/run_qa.py --only ProjectManagementInteractionTests --configuration Release --bubble-theme` from the repository root. The runner launches a temporary native app and verifies its completion receipt. The fixture opens Manage repeatedly in the same 400-point Tasks window and queues one Escape with the **Find a project** editor focused. An outgoing form in `DaBinMenuPresentation.swift` can stay mounted until its animation ends. Its keyboard monitor checks whether that presentation is still open before consuming the event. The fixture saves screenshots to `native/build/qa`.

Historical build 181 went to internal TestFlight with the fixes from the November 14 usability run. That release record lists its source hashes, Store configuration, and checks for Classic and Bubble. Sustained zoom on a 5,000-item archive still exceeded the 33 ms target. [Build 181 release record](../docs/qa/testflight-181/README.md) · [Local usability and durability results](../docs/qa/usability-2026-11-14/REPORT.md) · [Build 180 release](../docs/qa/testflight-180-final/README.md)

The November 12 records cover build 173's viewport repair and the earlier TestFlight delivery. [Build 173 installation receipt](../docs/qa/full-qa-172-2026-11-12/installed-173.json) · [Build 172 feature regressions](../docs/qa/workspace-172-2026-11-12/REPORT.md) · [Build 172 TestFlight receipt](../docs/qa/testflight-172-2026-11-12/release-status.json)

For comments, trace the card’s detail-focus request through `CaptureDetailPanels.swift` into the mounted native editor before dispatching input. The task comments fixture checks pointer Post, Command-Return, disk reload and failed-save retention. For the timer, `DetailScreen.swift` uses one `BuddyActionFlow` header subtree so resizing preserves the `TaskFocusControls` popover and its unsaved duration. `RedesignInteractionTests` requires its explicit completion marker.

## Historical build 157 repair boundaries

The source candidate at this checkpoint was **0.4.101 (157)**. Use the [repair report](../docs/qa/repair-157-2026-11-03/REPORT.txt) for changing validation and delivery status; this guide is not a pass receipt.

For drag failures, start at `NativeContentDrag.swift`: pending press/click replay is distinct from weak native-session ownership. AppKit may dispatch before `willBegin`; unregistering all card views must not release an existing native session. A route-return or pasteboard assertion does not prove a physical receiver accepted a drop. For project Select All, inspect the focused row's responder path and `SearchInputTests` native Edit-menu regression before adding a global key handler.

For document zoom, start at `CaptureExtendedCanvas.swift` and `CaptureZoom.swift`: Quick Look keeps logical bounds while its outer scroll view magnifies; published pan is in physical viewport units. Owner/item changes invalidate deferred geometry. Compare actual live glyphs and selected text/ranges separately from cached snapshots. For continuous workspace/preview frames, trace `WorkspaceZoom.swift`, `CornerController.swift` and host layout; final frame ownership, queued-frame cancellation and unchanged timing limits are separate assertions. `SearchTextIndex.swift` and `ProjectFileArchive.swift` own the bounded search/projection reuse paths.

Warnings remain evidence: the public SwiftUI-only probe reproduced List reentrancy, and private AppKit pasteboards reproduced sandbox-extension warnings with exact file reads. Neither attributes every DaBin warning. The original range truncation remains open despite complete membership/order checks; preserve the fixture and log before attempting a fix or suppression.

## Responsibility map

For a boundary regression, run `python3 native/scripts/check_architecture.py`
from the repository root. Its rule ID, original source path and line identify
the violated owner. Comments and string text do not count as dependencies;
executable interpolations and extensions in other files do. A missing or duplicate
protected type is a failure, not an empty successful scan.
Native QA and the strict lane run this guard automatically before production
compilation/typechecking and bind its source hashes; it is not an optional bypass.

For concurrency ownership, use the opt-in strict lane from the repository root:

```sh
python3 native/scripts/audit_concurrency.py --distribution direct --configuration Release --output /private/tmp/DaBinConcurrency-new-run
```

Choose a new result directory. `report.json` binds the command, source/header and
driver hashes, toolchain, complete checking flags and exit status; `compiler.log`
keeps all diagnostics. Fix the reported isolation or Sendable ownership instead
of adding an unchecked conformance merely to silence the lane. A successful
ordinary build is not a strict-lane result. Timeouts and source changes remain
failures, and the lane never changes the shipping Swift language mode.
Normal native compilation remains Swift 5 with warnings as errors. The opt-in
lane additionally checks the full app, including `DaBinMain.swift`, with complete
strict concurrency. Zero diagnostics in that lane do not mean the project has
migrated to Swift 6 or that lexical ownership rules are compiler-enforced modules.
The strict receipt also requires zero warning/error diagnostic headers in the
retained log, even with exit zero, and records their source/log locations. For
the search caches' deliberate lock-backed conformances, audit the field and
lock-order contracts in [the architecture guide](ARCHITECTURE.md) and run the
concurrent `BoundedTextSearchTests` cases; do not treat typechecking as runtime
race or deadlock proof.

| Area | Start here | Responsibility and boundary |
| --- | --- | --- |
| macOS lifecycle | `native/Sources/DaBin/DaBinMain.swift`, `AppDelegate.swift` | Start the AppKit session, show launch errors, decide whether quitting can discard unsaved work. |
| Composition and lifetime | `ApplicationCoordinator.swift`, `ApplicationSessionEvents.swift`, `VoiceSessionTermination.swift`, `AppDelegate.swift` | Connect the session graph, start external events explicitly and admit ordinary disposal through one voice-quiescence policy. AppDelegate handles quit decisions; views do not construct storage. |
| UI intent and navigation | `AppState.swift`, `BoardView.swift`, `NavigationHistory.swift` | AppState collects live membership and applies navigation; `NavigationReconciliation` transforms snapshots and reconciles renamed/deleted destinations and anchors. Preserve return context, draft ownership, search scope and selection. |
| Native window behavior | `CornerController.swift`, `CornerGeometry.swift`, `DesktopPresentation.swift`, `CaptureExtendedWindow.swift` | Native panels/event ownership, separate geometry and deduplicated layout/recording inputs. Reproduce physical display/input issues on a device. |
| Capture persistence | `CaptureStore.swift`, `CaptureRepository.swift` | The store coordinates captures, imports, removals and user-visible state; the repository owns atomic Core Data payload saves and rollback. |
| File ownership and derivatives | `OriginalFileStorage.swift`, `DailyArchive.swift`, `ProjectFileArchive.swift` | Validate/verify originals and paths; produce replaceable archive projections while preserving local edits. A readable generated sidecar is not the database commit. |
| Workspace and drafts | `WorkspaceStore.swift`, `DraftArchive.swift`, `CaptureDrafts.swift` | Saved organization/notes, complete pending note edits, recovery envelopes and three-way draft reconciliation. |
| Coordinated recovery | `ManagementTransaction.swift`, `ArchiveBackup.swift`, `CaptureSnapshotPayload.swift` | Coordinate workspace JSON with atomic metadata changes, preserve receipts across interruption, verify backup contents and refuse ambiguous replacements. Shared payload operations preserve exact receipt encoding separately from field-exclusion comparison encoding. |
| Task planning policy | `TaskPlanning.swift`, `CaptureStore.swift` | `TaskPlanningPolicy` calculates recurrence successors/anchors and preserves lifecycle/focus fields during edits. The store retains live-object admission, transactions, rollback and publication. |
| Task expiry | `TaskFocusSession.swift` | Construction is inert; explicit start owns injected events, queued reconciliation and the nearest-expiry timer. Explicit manual reconciliation does not start future wakeups. Shutdown invalidates queued generations and timer ownership. |
| Bounded metadata reads | `LocalMetadataReader.swift` | Open one regular descriptor, reject size before buffering, bound growth, and verify descriptor/path identity and timestamps. Callers own size budgets and error wording. |
| Clipboard retention | `ClipboardRetentionService.swift` | Load opt-in cleanup settings through the bounded reader; reject unreadable settings without enabling cleanup or overwriting the original. Recheck protected work before recoverable trash. |
| Card preview presentation | `CaptureCardPreview.swift`, `ProjectWorkspaceCard.swift` | Share ready/loading/excerpt/unavailable media states. Put filename fallback in the unavailable state while retaining separate authored titles and accessible identity. |
| Calendar styling and date editing | `CalendarControls.swift`, `ProjectDatePicker.swift`, `TimelineCalendarPicker.swift` | Shared theme, month navigation and selected/today/activity states; date replacement preserves local hour/minute/second while respecting the calendar. |
| Workspace opening dimensions | `SettingsWorkspaceSize.swift`, `CornerController.swift` | Appearance edits a window-sizing protocol. The native controller owns display fitting and persisted default dimensions separately from the last manual resize. |
| Project preview/open actions | `ProjectWorkspaceView.swift`, `ExplorerItems.swift` | Selection, inline inspector preview, double-click detail navigation and drag ownership remain independent. Compact presentation retains its opening behavior. |
| Voice capture and recovery | `VoiceAudioRecorder.swift`, `VoiceRecordingCoordinator.swift`, `VoiceCaptionMetadata.swift` | Mac audio/microphone capture, recording state, bounded stop/save, dated audio originals and interrupted-session recovery. |
| Local speech processing | `VoiceTranscriptionService.swift`, `VoiceTranscriptionController.swift`, `native/VoiceTools/Sources/DaBinVoiceHelper/` | One helper job per operation, opt-in pinned model downloads, local inference, cancellation and saved transcript/speaker metadata. |
| Connected AI work | `AIWorkSyncController.swift`, `AIWorkReceipt.swift`, `CodexSessionFolder.swift`, `CodexRolloutReader.swift`, `ClaudeChatImport.swift`, `FigmaMakeImport.swift` | Explicit source selection, bounded local history/receipt parsing, stable import identity, retained copies/references and source-specific import UI. |
| Saved task page | `TaskDetailContent.swift`, `TaskTitleField.swift`, `TaskOptionalDetails.swift`, `TaskAttachmentPreview.swift` | One outer task scroll; draft-backed title and options; retained hidden editor/Undo state; a separately owned full-screen image/PDF reader. |
| Rich notes and RTF admission | `RichNoteDocument.swift`, `RichNoteEditor.swift`, `ScratchpadView.swift` | Shared formatting-only RTF preflight before AppKit decoding; caller-specific encoded limits; separate note text/attachment budgets; native text storage, undo and save/export UI. Clipboard capture preserves rejected RTF-only originals, and indexing leaves them unindexed. Native-published plain text keeps its existing priority. |
| Preview and text indexing | `PreviewService.swift`, `PreviewRequest.swift`, `ContentIndexService.swift` | Cancellable derived work, token/generation admission and local extracted text. A delayed result must not change a deleted capture or authored task title. |
| Search | `Domain.swift` (`CaptureSearch`), `SearchTextIndex.swift`, `SearchTextCache.swift`, `SearchDateBoard.swift` | Exact matching/ranking, bounded normalized backing, date grouping and fallback rebuilds. Cache eviction cannot remove a hit. |
| Reading and zoom | `CaptureExtendedCanvas.swift`, `CaptureTextReader.swift`, `CaptureZoom.swift`, `CaptureImageResolution.swift`, `CaptureImageViewport.swift`, `CaptureImageRegion.swift`, `WorkspaceZoom*.swift` | The canvas chooses media; the native reader owns text layout, selection, anchors and teardown. The zoom model owns preview scale. Image resolution/regions, workspace scale, gesture ownership and scroll restoration have separate owners. |
| Robot presentation | `RobotCharacterView.swift`, `RobotView.swift`, `RobotProjectSignView.swift`, robot presenters | Shared artwork and animation/presentation state. Keep persistence and capture permission policy in their owners. |

Unprefixed Swift filenames in the table are under `native/Sources/DaBin/`.
The main application is intentionally one Swift module; these responsibility
groups are logical boundaries, not compiler-enforced dependencies. `AppState`,
`CaptureStore` and `CornerController` remain
large coordinators; artwork can also be lengthy. These boundaries do not claim
that every file is small. Prefer extracting a coherent policy or I/O primitive
when a concrete bug needs it, rather than moving unrelated methods during a QA
freeze.

## Follow one operation

**Launch:** `DaBinMain` → `AppDelegate.applicationDidFinishLaunching` →
`ApplicationCoordinator.init` → `CaptureStore.init`. The store establishes a
private root, loads the repository and resolves any pending management receipt
before its shared `WorkspaceStore` can observe a half-published organization
change. It then recovers removals/imports. Construction also creates hidden
panels, view bindings and inert external-event owners. Native notifications and
Escape belong to `CornerController.startWindowObservation`; automatic saved-focus
reconciliation/timer ownership belongs to `TaskFocusCoordinator.start`; calendar
events and startup maintenance belong to `ApplicationSessionEvents.start`.
`ApplicationCoordinator.start` invokes these explicit boundaries only after
callbacks are connected, then starts intake/import services and schedules bounded
derivative/archive repair. A component host can explicitly start window observation
without starting pointer polling. Archive opening still performs its necessary
validation/recovery I/O; inert event construction does not mean no archive was
read. AppDelegate requests a visible board on every normal cold launch; reopening
shows the existing route. If construction throws, the delegate shows an archive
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
`TaskTitleField` / existing draft-backed controls → `AppState.saveDetail`.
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
`manageCards` → validated plan → `CaptureSnapshotPayload` typed reassignment/trash
operation → `commitManagement` →
`ManagementTransaction.begin`. Watch the prepared journal, workspace exchange,
single metadata commit, commit marker and receipt retirement. During recovery,
the combination of exact metadata bytes, artifact bytes and persisted inodes
decides rollback versus committed cleanup. A directory name or cached display
flag is never filesystem authorization. Backup restore uses the same recovery
boundary for additive changes; it does not replace authored conflicts silently.
For receipt mismatches, distinguish `CaptureSnapshotPayload.encoded` (exact
sorted-key `JSONEncoder` bytes) from `comparing` (field exclusions followed by
`JSONSerialization`). Passing payloads through a live `Capture` can migrate
legacy optionals and change this preservation boundary.

**Task planning/completion:** `CaptureStore.setTaskPlanning` /
`setTaskCompleted` → `TaskPlanningPolicy` edit or recurrence calculation →
the store's existing snapshot/transaction and persistence path. Inspect cadence
anchor, lineage, completion fields and focus state before treating an ordinary
edit as permission to replace those fields. The policy computes a successor;
only the store admits and commits it with the completed occurrence.

**Resume a project:** deliberate UI action → `AppState.recordAgentAction` / `recordManualFiles` / completion hook → `WorkspaceStore.save` → observed `ProjectResumeStrip`. Inspect `projectResumeHistory[project]` before diagnosing rendering. Check `resumeItem` ownership, `resumeDestination` and optional digest separately from `resumeSource`; the latter derives its URL from recorded provider identity, never prompt text. Byte verification can fail after metadata routing succeeds. An unavailable copy must not open the current workspace file. File batches recheck every member before entering their temporary project scope.

The first manual/import/completion action must render without remounting. A newly recorded inline review must wait until the project is revisited so its card does not shift. `ProjectResumeTests` compares the original mounted render, tests source and saved-copy controls independently, and intercepts URLs with `OpenURLAction`. Its own-process AX request initializes SwiftUI's accessibility bridge; a missing AX tree is distinct from a blank rendered view. Set `DABIN_PROJECT_RESUME_QA_OUTPUT` to retain the fictional renders.

**Saved-copy integrity without loading a payload:** Resume admission and the approval popover use `AIWorkConversationRenderer.hasVerifiedContents`. Trace its existing safe resolver and `verifiedContents(..., retaining: 0)` scanner if a valid copy appears unavailable; inspect cancellation, expected byte count/digest and descriptor/path stability before changing UI state. A valid empty file succeeds; a same-size tail change, growth, truncation, missing file or symlink must fail. `AIWorkPresentationTests` covers these cases and a successful retry after cancellation. The approval label does not itself approve a revision, and byte-consuming preview/comparison APIs remain separate. This is a source-level allocation change, not a measured performance result.

**Relative project dates:** trace `WorkspaceDateWindow` into `ProjectWorkspaceView.visibleItems`. The predicate and cache key must share one resolved date/zone context. `ProjectWorkspaceStateTests` injects dates around midnight, DST and timezone changes without changing the system clock. A stale relative view can occur even when archive membership is unchanged.

**Task attachment lookup:** `CaptureStore.attachments` → lazy `CaptureAttachmentIndex`. A stale child list indicates a missing membership or parent-change invalidation; never patch it by returning an unrelated project's attachments. `CaptureAttachmentIndexTests` covers ordered live/trash families and observer/rollback behavior.

From the repository root, a focused diagnostic run is:

```sh
python3 native/scripts/run_qa.py --only ProjectResumeTests --only ProjectWorkspaceStateTests --only CaptureAttachmentIndexTests --configuration Release --distribution app-store
```

This is a selected-suite run. Its fresh source hashes and completion markers do not replace the full QA campaign, hardware-specific performance checks or Apple's delivery receipt.

**Back/Forward after management:** `AppState` captures current membership and
project renames → `NavigationReconciliation.resolve` →
`NavigationHistory.reconcile` → state restoration. Check capture/presentation
membership separately from native focus and viewport application. The transform
must not reach into the live store or let a missing detail retain stale anchors.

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

**Startup:** `ApplicationCoordinator.start` → explicit focus/session-event/native
observation starts → optional intake/imports and derivative repair. Check actual
event delivery, pending countdown metadata and timer/observer effects before
interpreting lifecycle flags as proof of inert construction. Component hosts
can call `CornerController.startWindowObservation` without starting pointer polling.

**Native redraw:** AppState's `desktopLayoutInputs` → settled main-run-loop read
→ Equatable deduplication → debounced `resizeBoard`. Recording uses a separate
`DesktopRecordingInputs` key and `refreshProjectRecording`. An unrelated text or
status-wording edit should not invalidate native geometry. A feature that changes
height must update a relevant input/revision rather than restore blanket
whole-state resizing. `CornerGeometry` is read-only measurement/placement; actual
screen and event ownership remains `CornerController`.

**Escape after a menu action:** inspect `BubbleMenuOutsideClick.Bounds.current(in:)`
and the request's live `ownsInput` predicate before changing the window's Escape
handler. SwiftUI can retain the outgoing menu view during its fade. Its logical
presentation ID must already have released input, including pointer/scroll and
queued reveal callbacks. A still-open submenu keeps first choice; a closed picker
must not consume the first Escape intended for embedded project management.

**Recording/reminder handoff:** the coordinator first acquires protection from
published pause/runtime values; `DesktopRecordingInputs` includes actual capture
enabled/running gates as well as the sign. `refreshRecordingPresentation` must
establish Corner's real named-project/voice owner before releasing the same
startup revision. The revision-checked settled completion also releases failed
startup (for example screenshot-only capture without a folder bookmark), while
explicit Pause retains its own policy. Inspect `captureStartupHold`,
`captureStartupRevision` and Timer's pause/project flags together; changing their
order can flash an overdue alarm or suppress it indefinitely. Keep both the
successful header/resume and unavailable-source coordinator regressions intact.

**Quit/disposal:** `AppDelegate.applicationShouldTerminate` →
`ApplicationCoordinator.prepareForTermination` → `VoiceSessionTermination.prepare`.
The shared producer stops/saves the admitted recording, waits for any
interruption-owned save and awaits transcription/helper cleanup. A timeout keeps
DaBin open; late producer completion cannot auto-quit or authorize teardown of a
replacement recording. A successful attempt re-enters ordinary archive/removal,
incoming-content, note-flush and draft checks. `shutdownAndWait` uses the same
policy for direct session disposal. Synchronous `shutdown` returns false until
voice is quiescent, then terminally cancels events, repair, retention, imports,
derivatives, native panels and updates. Admission compares helper generation/kind
and recording identity, not just the capture ID; an automatic transcript must
have the matching save receipt. Cleanup retires private handles before publishing
idle so reentrant completion observers cannot lose a newer job. Scheduled reminders
survive ordinary disposal.

`applicationWillTerminate` persists drafts and calls `processWillTerminate` because
macOS has already committed to exit. That path requests speech cancellation,
retains the written audio/recovery journal and finalizes owned event/panel cleanup
without pretending it can await an unfinished save.

**Audio ownership:** the hardware callback → bounded deep-copied `OwnedPCMChunk`
→ `VoiceAudioFileWriter` private serial queue → CAF tracks → final export. The
writer lock admits buffers and owns the pending/clock/failure state; it is not
the file-I/O queue. To observe the admitted prefix without closing recording,
await `waitForPendingWrites` on the writer, not a barrier on an injected target
queue. Check per-session generation and exact helper receipts separately from
whether an audio buffer or export has finished.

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

In the historical 17 October redraw experiment, `CornerController.swift`,
`WorkspaceZoomPerformanceTests.swift`, `WorkspaceZoomTests.swift` and
`PreviewZoomOwnershipTests.swift` were restored to that campaign's baseline;
its candidate versions were preserved outside the repository. No normal-paint
witness ran. This describes that experiment rather than the bytes of a later
candidate. The locked native eligibility failure remains evidence; it is not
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
