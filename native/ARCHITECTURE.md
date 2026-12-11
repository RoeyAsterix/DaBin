# DaBin native application architecture

DaBin is an Apple Silicon macOS application built with Swift, AppKit, SwiftUI and Apple's system frameworks. Ordinary capture and browsing run locally without a browser runtime, local web server or remote backend. Optional voice transcription runs in a bundled, short-lived helper built with the pinned FluidAudio dependency; explicit model setup downloads its weights. Direct-distribution updates use a separate bundled installer. Neither helper is an always-running background service.

For operation traces, useful breakpoints and per-suite failure logs, see the
[module and debugging guide](DEBUGGING.md).

## Boundaries

| Layer | Responsibility | Main files |
| --- | --- | --- |
| Entry and macOS lifecycle | Start the application, respond to reopen/quit, present native quit decisions | `DaBinMain.swift`, `AppDelegate.swift` |
| Composition | Own one archive, services, preferences, state and panel controller; start session events explicitly; admit ordinary teardown only after voice is quiescent | `ApplicationCoordinator.swift`, `ApplicationSessionEvents.swift`, `VoiceSessionTermination.swift` |
| Native commands | Standard macOS About/Hide/Quit, responder-chain editing and explicitly registered global search/capture chords | `ApplicationMenu.swift`, `QuickAccess.swift` |
| Desktop integration | Per-display reveal targets, robot and panel lifetime, paste/drop destinations, keyboard focus and animations; separate geometry and Equatable presentation inputs | `CornerController.swift`, `CornerGeometry.swift`, `DesktopPresentation.swift`, `RobotView.swift`, `RobotCharacterView.swift`, `RobotMotion.swift`, `RobotLifecycle.swift`, `RobotAppFrameView.swift`, `AutoCaptureRobotCelebration.swift`, `AutoCaptureRobotPresenter.swift`, `DailyCaptureView.swift`, `WindowDragHandle.swift` |
| Presentation | Inbox/Today/Workspace shell, persistent search, Add/More menus, date browsing, hourly summaries and shared cards; no database construction | `BoardView.swift`, `LibraryScreen.swift`, `TrashScreen.swift`, `NewNoteScreen.swift`, `DayExportUI.swift`, feature screen files, shared capture components |
| Saved task presentation | One scrolling task page, native title editing, persistent optional sections and a separate full-screen attachment reader | `TaskDetailContent.swift`, `TaskTitleField.swift`, `TaskOptionalDetails.swift`, `TaskAttachmentPreview.swift` |
| State and domain | Navigation, drafts, chronological membership, filters, task carryover, source facts, selected-day and fixed-week search context, and deterministic day/week export text | `AppState.swift`, `NavigationHistory.swift`, `CaptureDrafts.swift`, `Domain.swift`, `TaskPlanning.swift`, `DayExport.swift` |
| Capture intake | Read only explicit paste/drop transfers; preserve receipt time; coordinate promised files and partial failures | `InputService.swift` |
| Optional automatic intake | Gate opt-in clipboard and screenshot-folder monitoring; retain the user-selected folder grant; apply source exclusions and duplicate suppression; stop promptly on pause, disable and shutdown | `AutoCaptureService.swift`, `ScreenshotFolderMonitor.swift`, `AutoCaptureFingerprint.swift`, `AutoCaptureSettings.swift` |
| Capture copy | Reconstruct one visible action from immutable text/link values or validated managed originals, then write native representations with a private DaBin-origin marker | `CaptureClipboard.swift`, `CaptureCopyButton.swift`, `AppClipboard.swift` |
| Persistence | Transactional metadata, owned originals, readable dated archive, recoverable trash, validated backups and interrupted-operation recovery | `CaptureStore.swift`, `CaptureRepository.swift`, `CaptureSnapshotPayload.swift`, `ArchiveBackup.swift`, `DailyArchive.swift`, `OriginalFileStorage.swift`, `CaptureRemoval.swift`, `LocalMetadataReader.swift` |
| Disposable previews | Bounded parallel local previews, optional website requests, cancellation/timeout bridging, cache regeneration | `PreviewService.swift`, `PreviewRequest.swift` |
| Expanded reading | Canvas/media choice; native selectable text and reading lifecycle; preview zoom model; window geometry stays with the controller | `CaptureExtendedCanvas.swift`, `CaptureTextReader.swift`, `CaptureZoom.swift`, `CaptureExtendedWindow.swift` |
| Local content index | Bounded on-device Vision/PDFKit/text extraction, legacy indexing, retry and removal-safe publication; no network collaborator | `ContentIndexService.swift` |
| Reminders and focus expiry | Serialized scheduling, revision checks, permission feedback and explicit-start wake/activation reconciliation; one nearest-expiry task timer | `ReminderService.swift`, `ReminderLifecycle.swift`, `TaskFocusSession.swift` |
| Voice captions | Audio-device lifetime, interrupted-recording recovery, journalled import and optional local speech jobs | `VoiceAudioRecorder.swift`, `VoiceRecordingCoordinator.swift`, `VoicePendingArchive.swift`, `VoiceTranscriptionController.swift`, `VoiceTranscriptionService.swift`, `VoiceTools/` |
| Connected work imports | User-selected Codex history/receipts and explicit Claude/Figma imports; retain source identity and import scope | `AIWorkSyncController.swift`, `AIWorkReceipt.swift`, `CodexSessionFolder.swift`, `CodexRolloutReader.swift`, `ClaudeChatImport.swift`, `FigmaMakeImport.swift` |
| Preferences and policy | Shared local theme, board placement, robot-home, previews and Auto Capture settings; accessible bundled privacy information | `ThemeSettings.swift`, `RobotPlacementSettings.swift`, `AutoCaptureSettings.swift`, `PrivacyInformation.swift`, `Resources/` |

The main application intentionally remains one Swift module. The Xcode navigator groups these logical boundaries; compiler-enforced app-module isolation is not implied. Application sources remain in one flat directory so the portable build and Xcode inventory use the same files. `VoiceTools` is a separate Swift package. `AppState`, `CaptureStore` and `CornerController` own workspace intent, storage transactions and native interaction respectively; named policies, session-event ownership and presentation inputs separate their calculations and lifecycle responsibilities. The checks below enforce selected contracts without introducing frameworks solely to reduce file length.

### Boundary checks

The native QA runner and strict-concurrency lane enforce these contracts before
production compilation/typechecking and retain the guard receipt. A failure blocks compilation;
guard/scanner hashes also bind the QA inputs and compilation cache. Run
`python3 scripts/check_architecture.py` from `native/` for the same offline check.
The check can write a new JSON receipt
with `--report-output /path/to/new-report.json`.

| Contract | Enforced boundary |
| --- | --- |
| `navigation.snapshot` | `NavigationReconciliation` resolves captured identities and snapshots without stores, services, native UI or asynchronous effects. |
| `task.planning` | `TaskPlanningPolicy` computes task rules without persistence, application state or native presentation. Reading the explicitly supplied `Capture` remains MainActor-bound. |
| `capture.payload` | `CaptureSnapshotPayload` transforms versioned values without constructing live captures or performing I/O. |
| `storage.construction` | Archive/workspace/repository/Core Data construction stays at the declared composition/storage owners; feature views can receive existing owners. |
| `voice.helper` / `voice.protocol` | FluidAudio stays in `VoiceTools`; the shared request/result protocol remains Foundation-only and contains no app/service/effect owners. |

The guard inspects protected types and their extensions, preserves executable
string interpolations, ignores literal text/comments, checks both conditional
branches, and fails if a protected declaration disappears or becomes ambiguous.
Its fixture tests cover real regressions and these lexical edge cases. This is
selected ownership enforcement, not a complete semantic dependency graph;
aliases, factories and new boundaries still need code review. It imposes no file
length target and has no growing list of ignored diagnostics.

The separate opt-in concurrency lane is:

```sh
python3 scripts/audit_concurrency.py --distribution direct --configuration Release --output /private/tmp/DaBinConcurrency-new-run
```

The result directory must be new. Use `--distribution app-store` for that channel
or `--plan-only` to inspect the exact command without compiling. The lane uses
the full production source/header inventory including `DaBinMain.swift`, the native runner's
channel definitions, Swift 5 language mode, complete strict-concurrency checking,
and warnings as errors. It retains every compiler diagnostic and the exact
command, toolchain, source hashes and source-drift result. A nonzero compiler
result, missing input/toolchain identity, timeout or changed source cannot pass.
The retained log must also contain zero warning/error diagnostic headers, even
if the compiler returns zero; some SDK warnings are not promoted by its flag.
The receipt records their locations/counts and the log hash. No warning baseline
or exemption turns a failure into a pass. This typecheck
does not run or link the app, compile speech dependencies, or change shipping
language settings; only a source-bound successful receipt establishes a pass.

## Ownership and shutdown

`ApplicationCoordinator` constructs the primary archive, services, preferences and native controllers, then connects their callbacks. `CaptureStore` owns the shared workspace; `AppState` also constructs feature owners for drafts, retention, focus sessions, voice recording and transcription. Views receive this graph rather than constructing a database. Tests can inject temporary storage, isolated preferences, fake notification clients, application/workspace event centers and synthetic pointer positions.

Startup is idempotent. Archive opening and hidden native view construction remain explicit setup, but constructing the session does not start its calendar maintenance, focus expiry, desktop notification/Escape observers or pointer driver. `ApplicationCoordinator.start` starts `TaskFocusCoordinator`, `ApplicationSessionEvents`, desktop observation and optional intake/import services after callbacks are connected. `ApplicationSessionEvents` owns calendar/day/wake delivery and its cancellable startup-maintenance task; `TaskFocusCoordinator` owns its injected event subscriptions, generation-tagged queued refresh and single nearest-expiry timer. An explicit manual focus reconciliation is still allowed before automatic observation starts.

`CornerController.startWindowObservation` is the component-host seam for native notifications, Escape and deduplicated layout/recording updates. Production `start` owns it together with pointer monitoring. `showBoard` admits observation when a component is opened directly. Shutdown removes observers from their injected centers, stops pointer/animation timers and event monitors, and detaches native hosting views before closing panels. It also stops automatic intake/imports, calendar/focus work, queued previews and indexing. A reconciliation or disposable derivative write already underway may finish; stopped owners reject stale callbacks. Saved system reminders survive normal quit. The app installs no launch-at-login service, so Auto Capture operates only while DaBin is running.

`VoiceSessionTermination` owns one serialized voice-quiescence policy for AppKit quit and direct disposal. It saves an admitted recording, waits for an interruption-owned save, then awaits transcription/helper cleanup. A replacement recording cannot be stopped by an older attempt. Timeout/cancellation keeps teardown unadmitted; late producer completion never requests application termination. `AppDelegate` only handles the user's quit decisions and calls `prepareForTermination` before re-entering ordinary draft/import checks. Direct callers use `shutdownAndWait`; synchronous `shutdown` returns `false` while voice is not quiescent and never silently discards active work. Admitted shutdown is terminal and idempotent.

Admission binds actual work identities before any await: recording-session UUID
and helper-generation UUID/kind, including availability requests. A transcript
started by the admitted save is included only through its exact automatic-work
receipt matching that recording session and saved capture. A later retry of the
same capture is different work and cannot be cancelled by the earlier attempt.
Transcription cleanup retires private task/identity handles before publishing
idle, so a reentrant observer's newly admitted work cannot be erased by old cleanup.

`AppDelegate.applicationWillTerminate` calls `processWillTerminate` after macOS
has committed to process exit. This terminal fallback cannot await saving: it
preserves the recording recovery journal, requests immediate speech cancellation
and invokes the same idempotent final teardown. It is distinct from ordinary
quit admission and does not claim that an unfinished export completed or that
all microphone samples reached durable storage.

Native layout observes `DesktopLayoutInputs` rather than every AppState change. The key contains route/filter/project/date and relevant capture/visibility/layout revisions, not draft text or notification wording. `DesktopRecordingInputs` separately identifies the visible project sign, color, pause/source and motion state. Both are read after published storage settles and deduplicated before native work. The coordinator observes actual recording preferences/runtime/voice phase rather than forwarding whole-state invalidation. `CornerGeometry` owns read-only panel measurement, reveal-target and frame calculations; native event ownership stays in the controller. No performance budget is established merely by this separation.

Menu input ownership is separate from the lifetime of its animated view.
`BubbleMenuRequest.ownsInput` reads the live presented state and presentation ID;
`BubbleMenuOutsideClick.Bounds` uses that predicate for current-owner lookup,
pointer/scroll handling and deferred reveal. A closed menu can finish fading
without consuming Escape or scrolling the next page. A superseded owner's
teardown cannot remove its replacement. An actually open submenu retains its
existing keyboard priority.

Recording presentation uses acquire-first handoff. A published pause/runtime
transition acquires the reminder hold before Corner can synchronously publish
a sign change based on old stored values. Enabled/running lifetime facts also
belong to the deduplication key even when the visible sign is unchanged. After
the synchronous startup or a coalesced, revision-checked settled turn, Corner
establishes the actual named-project/voice owner while the hold remains acquired;
only then may that exact transient hold be released. Reentrant newer transitions
invalidate older completion. Failed or externally enabled-but-unavailable sources
settle too: they cannot claim an endless startup hold over reminders. Explicit
Pause remains its separate persistent visibility policy. Unfiled capture has no
named-project sign and follows the normal reminder presenter once transient work
settles.

### Audio buffer and file-queue ownership

`VoiceAudioFileWriter` protects admission, active-time clock, pending count and
failure callback with its lock; file handles, tracks, byte charges and final
result belong to its private serial file queue. An injected queue is only a
scheduling target, including when that target is concurrent. At most eight
bounded PCM chunks are admitted at once. `OwnedPCMChunk` makes a producer-owned
deep copy before the callback returns and transfers that private buffer to the
serial consumer; the mutable SDK buffer type is not globally declared Sendable.
Failure callbacks run after unlocking.

`waitForPendingWrites` inserts its continuation on that private serial owner
under the same admission lock. It fences exactly the prefix admitted before
that point, without stopping capture, closing CAF handles or beginning export.
A fence on the external target queue would not establish this ordering. Actual
audio-device capture and permission behavior require separate hardware validation;
synthetic writer/ownership tests are not a meeting-recording qualification.

### Search-cache synchronization

`PreparedSearchText` and `SearchTextBacking` are checked `Sendable` immutable
values/objects. Their mutable synchronization owners deliberately use
`@unchecked Sendable` with the following concrete contracts, rather than moving
search work onto the main actor or ignoring a compiler diagnostic:

| Owner | Synchronization contract |
| --- | --- |
| `SearchTextCache` | One NSLock protects entries, LRU links and byte charges. Only immutable prepared values escape. Sendable eviction callbacks run after unlocking. |
| `SearchTextBackingBudget` | One NSLock protects memory/disk charges, owned files and directory state. The encryption key is immutable. The notification token is assigned during init and removed during deinit; its callback only enters locked cleanup. |
| `SearchTextIndex` | Source/key/cache/slot references are immutable. The preparation lock serializes cache/backing selection, full preparation and its diagnostic counter. Eviction captures a weak backing slot, never this index or its preparation lock. |
| `BackingSlot` | One NSLock protects generation and backing value. Restore snapshots a strong immutable value before reading it. Preservation builds outside the slot lock and rechecks generation before publishing, so a delayed body-only eviction cannot replace newer snippet backing. |

Releasing an old slot value can acquire the budget lock, but budget operations
never acquire a slot/cache/index lock. Cache callbacks do not acquire an index's
preparation lock. This keeps the actual call graph acyclic during cross-index
eviction. `BoundedTextSearchTests` exercises concurrent cache/budget operations,
reentrant cache callbacks, cross-index preparation and a barrier-delayed stale
eviction. Worker results use a separate locked test box; assertions run after
workers finish. These contracts require their own source-bound runtime results;
a concurrency typecheck alone does not prove freedom from races or deadlocks.

Every normal cold launch shows the board. After dismissal, screen corners are the default reveal target; settings also support a compatible built-in camera island or both target types. Displays without camera-island geometry use the selected external corner, which defaults to top right. Clicking the revealed robot resumes the current board context. Pausing Auto Capture stops automatic intake and its recording sign while manual robot access remains available; a separate voice session keeps its own recording indicator. Reopening the running app shows the current route. Native About, Hide, Show All, Settings and Quit commands are available when DaBin is active.

## Persistence invariants

- Current snapshots use schema 13 for AI work, schema 12 for voice captions and schema 11 for other records. Earlier schema 9 added optional task planning (workday, deadline, priority, effort, order, checklist and recurrence lineage); schema 8 retained task attachments. Schema 7 added optional pin, project and deletion-date fields; old records decode unpinned, unfiled and active. Schema 6 added the local-content-index fields; schemas 1–5 decode with an empty pending index. The Core Data model remains stable because each record stores one versioned JSON payload.
- Converting an existing capture to a task persists a separate `convertedToTask` flag introduced in schema 5; `kindRaw` remains the original content type. Older records still decode without that flag. `isTask` combines legacy task records and converted content, so previews and clipboard payloads retain the original content while filters, reminders and carryover use task status. Conversion saves in place, is idempotent and rolls back the flag on metadata failure.
- Task cards are presented individually outside imported batches and automatic-hour summaries. The original action still contributes to its hour's count; summary placement follows its remaining non-task content. Exports retain original receipt grouping and include task status without moving or duplicating receipt dates.
- Receipt date/time and source metadata remain facts about the original capture.
- Automatic records retain their automatic origin and stable action identity. Source-application metadata is best effort and must never be presented as authoritative provenance.
- Imported source files are copied and verified; their external originals are not moved or edited.
- Card copy reads only persisted values and DaBin-managed originals. It never reopens the external source path, and a missing member prevents a grouped action from partially replacing the clipboard.
- Core Data is the authoritative index. Readable folders and thumbnails are managed derivatives or owned copies, not an alternative mutable index.
- A failed import compensates its own work; recoverable interrupted imports retain a journal and verified bytes.
- Removal commits the metadata deletion before removing owned files. A durable intent handles cleanup retries before import recovery. Deleted or stale objects cannot upsert themselves through service saves.
- Preview metadata may enrich ordinary link titles, but a converted task owns its title; a late derivative result cannot replace that title.
- Preview work is quiesced before capture removal. Callback cancellation, completion and timeout produce one result; late results cannot restore a removed record or update capture metadata after session shutdown.
- Content indexing is separate from preview state and link-preview consent. It reads only DaBin-managed immutable originals, runs with one local worker, retains a prior index if rebuilding fails, and is quiesced before removal. Images use Vision, PDFs use native text plus per-page OCR fallback, and supported text documents are decoded locally. Empty successful recognition is terminal; explicit page, byte and character limits bound work.
- Parallel cache-folder creation tolerates a validated existing directory, while rejecting symlinks and obstructing files.
- Minimize is a persisted presentation preference. It does not discard content, comments, reminders, task state or searchability.
- Notification work rechecks the current capture/revision after each suspension, so stale scheduling cannot override a newer edit/removal.

## Optional Auto Capture boundary

Auto Capture is a separate, explicit intake mode and defaults off. Constructing its settings does not read the clipboard or request folder access. Enabling it requires a user action; a later launch restores the saved enabled/paused preferences. The screenshot path is selected through the system folder picker; its security-scoped bookmark is stored locally and resolved only for that user-authorized location.

The clipboard observer establishes the current pasteboard change count as its baseline after Auto Capture is enabled or resumed. It processes only later changes, rather than importing content already present when monitoring began. Turning Auto Capture off or pausing it tears down clipboard polling and screenshot-folder observation immediately. Restarting monitoring takes a fresh baseline. Normal explicit paste and drop continue to use `InputService` independently of this mode.

`AppClipboard` centralizes explicit outgoing copies and appends the private `com.dabin.mac.clipboard-origin` type while retaining native item order and representations. Auto Capture checks advertised board/item types before loading any payload. This marker suppresses DaBin's own recording only; it does not request concealment from other clipboard tools. Intentional manual Paste still uses the normal intake path.

Native text editors bypass explicit copy helpers. `AutoCaptureService` therefore consumes clipboard changes while a DaBin window owns keyboard focus, even when a nonactivating panel leaves another app frontmost. A process-local `NSWindow.didResignKeyNotification` consumes the final counter synchronously at focus handoff, without a delayed task or new timer. DaBin's own stale source exclusion is cleared while any still-frontmost excluded external application remains protected through copy-then-switch. Activation notifications are handled synchronously on the main actor; this clipboard boundary does not change screenshot attribution.

Folder observation records the existing image files as a baseline, then covers new screenshot images written to the selected save location. macOS exposes no public notification that identifies every screenshot produced by the system, so DaBin does not claim system-wide screenshot detection. A screenshot whose destination is the clipboard can be considered through the post-enable clipboard-change path; a screenshot saved outside the chosen folder is not supplied by the folder observer. Neither path requires screen recording or captures the live screen itself.

Attribution to a source application is a best-effort sample of available macOS application state near receipt time. It can be missing or imprecise and is never treated as verified file provenance. DaBin's own bundle identifier and a default set of password-manager bundle identifiers are excluded. The settings model can retain an explicit exclusion set, but attribution limits make exclusions an additional guard rather than a promise to identify every content origin. Pause or disable Auto Capture for work that should not be observed.

For single images, a bounded normalized-pixel fingerprint suppresses an opposite-channel repeat that arrives through the screenshot folder and clipboard within the short duplicate interval. A later copy or a repeat through the same channel remains a distinct user action. Successfully saved automatic records remain local, use the normal transactional archive, and never initiate website-preview fetching. Preview eligibility for manually saved links is a separate preference.

Automatic records keep a stable action identifier so one user action that yields several records stays together. Daily collapses a busy civil-clock hour into an expandable summary once the hour reaches four successful automatic actions; the immutable receipt day, local hour and UTC offset define that group. Filtering affects visible members without changing whether the original hour qualifies.

After a successful automatic save, a reused nonactivating, click-through robot panel appears briefly on the hardware primary display. A shuffled bag selects among ten eating reactions, retaining the previous three choices across shuffle boundaries so they cannot repeat. One value timeline sequences anticipation, climb, eating, reaction and complete retreat in about 1.8–2.6 seconds. Saves arriving while the token remains visible update its exact `×N` action count; later arrivals form one bounded follow-up aggregate. Board and manual-interaction suspension are independent and must both clear before feedback resumes. A real camera-island rectangle sets the built-in placement and visual edge; external-primary placement remains top-right. Reduce Motion replaces the full performance with a short static peek, success check and opacity fade. The panel confirms saved work, opens DaBin when clicked, contains no sound, does not accept paste/drop input, uses the public macOS window-sharing exclusion, and is presented only after persistence succeeds.

## Connected work and recovery

`WorkspaceStore` owns one atomic `Workspace.json` sidecar: per-project scratchpads, shelf references, snippet names, processed Inbox IDs, selected project and per-project selection. Each scratchpad retains searchable plain text and optional self-contained RTFD. Staging immediately owns the complete pending document; a 350 ms debounce coalesces disk writes. Failed writes retain the full document and expose a retry. Capture metadata remains in Core Data; a shelf entry never duplicates or owns the external source file. Workspace backup restore is additive and rejects conflicting authored notes before committing.

`ProjectResumeAction.swift` owns bounded return receipts and backup merging; `ProjectResume.swift` owns live target/project validation and navigation; `ProjectResumeStrip.swift` owns presentation and cancellable verification; `ProjectFollowUpPicker.swift` edits an explicit task-planning link. Workspace history stores at most eight actions per project, containing IDs, a short label and optional retained-copy digest, not file payloads or prompt bodies. Project rename preserves action IDs; delete clears them and records a deletion date for additive restore. Moving all contents clears stale source history. A later read always rechecks current ownership.

Saved-copy opening verifies retained bytes against the recorded digest. Provider continuation uses the validated source conversation identity and stays separate from the saved-copy destination. Reference-only exchanges never acquire replacement file bytes. The strip reads the observed workspace directly; a new inline review waits for the next project visit so it does not shift the clicked card. `ProjectResumeTests` covers these boundaries with temporary archives and intercepted provider URLs; its result is a separate release gate, not implied by this document.

`AIWorkConversationRenderer.hasVerifiedContents` handles integrity-only checks for Resume and the approval popover. It reuses `verifiedContents` with a zero-byte retention limit: every byte is still read and hashed through the existing 64 KiB scanner, with the same owned-path resolution, no-symlink descriptor admission, size/hash and file-identity checks, and cancellation boundaries. It avoids an additional file-sized returned payload; it does not reduce full-file I/O or establish a measured RSS or latency improvement. Readers and comparisons that need contents retain the existing byte-returning API.

`WorkspaceDateWindow.swift` resolves one immutable civil-date window for a filtering pass. Project result-cache identity includes those same bounds and the time zone, so Today/Last 7/Last 30 results refresh after calendar rollover or wake without an archive write. Explicit date selections remain fixed. Timestamp-based notes use the window's captured time zone.

`CaptureAttachmentIndex.swift` builds separate lazy parent indexes for live and trashed captures. Subsequent lookups touch only a task's attached records; combining memberships merges already ordered children. `CaptureStore` invalidates membership caches when arrays change, and its parent-change boundary invalidates both before and after the setter to cover synchronous published observers and rollback. The index retains metadata objects only, not attachment contents.

`RichNoteDocument` owns RTFD encoding/validation, embedded-file/image handling and visual PDF copies. External rich documents are preflighted before AppKit parsing: encoded/text limits, safe wrapper paths, bounded single-frame image metadata, aggregate pixel/depth and reference-count budgets. Plain RTF accepts formatting without inline picture/object/binary payloads. Native editor insertions and saves use the same policy. Display can show a read-only plain projection of rejected saved bytes, while PDF export must parse rich bytes strictly and report failure; it cannot silently flatten that fallback into a successful copy. `RichNoteEditor` owns native text input, paste/drop, formatting, per-document undo and bounded read-only card previews. `NoteDrawingView` owns pen strokes and PNG rendering; insertion embeds that image in the note. `ScratchpadView` coordinates project context, toolbar actions and exports without owning persistence.

`TaskPlanning` separates an immutable receipt from the chosen workday, deadline and notification reminder. Completion can atomically create one linked next occurrence. The cadence anchor prevents monthly drift; completion never generates an unbounded missed-period backlog. Attachments remain on the original occurrence and are reachable through the previous-occurrence link.

`TaskPlanningPolicy` owns recurrence successor/anchor calculations and the fields
that a planning edit must preserve, including completion and running focus state.
`CaptureStore` remains responsible for live-object admission, transaction order,
rollback, publication and persistence; choosing a successor does not commit it.

`CaptureDrafts` owns composer/detail models and checklist draft validation. Its shared recoverable-edit predicate includes text, pending checklist changes, an unsubmitted comment and an active comment edit. `AppState` coordinates those models without embedding their definitions.

`DraftArchive` stores composer, detail and complete pending project-note documents, including RTFD attachments and formatting-only edits, in private `Drafts.json`, separately from committed capture records. The plain-text projection remains compatible with older recovery data. Invalid recovery files are preserved instead of overwritten. Quit flushes recovery data and presents an explicit decision when a recovery write failed or project notes still have uncommitted changes.

`AppState` preserves search return route, filter, detail/draft identity and temporary-page return destinations. Restore commits saved content before scheduling reminders; single and batch restore feedback retains failures and checks current reminder ownership before showing a warning. Bounded route-chain checks prevent Back loops when search, settings and composers are nested. The native controller keeps expanded geometry separate from the saved compact frame; content remains mounted when occluded while decorative animation stops.

`NavigationReconciliation` in `NavigationHistory.swift` transforms a stored
navigation snapshot against explicit capture, project, note and presentation
membership values. It owns rename resolution and removal of stale destinations
and anchors. `AppState` still collects those live memberships and applies the
result; the policy does not own stores, observation or native focus.

`CaptureSnapshotPayload` centralizes management edits to a versioned snapshot
without constructing a live `Capture` and triggering unrelated legacy migration.
Its typed operations reassign a project or mark a capture trashed. Exact receipt
bytes retain sorted-key `JSONEncoder` encoding; preservation comparisons retain
their separate `JSONSerialization` contract. Project/card management choose the
operation, while `ManagementTransaction` owns validation, publication and
recovery.

Production startup loads authoritative metadata before beginning readable-folder repair and preview/index preparation in small cancellable batches. New saves still commit their changed records immediately. `CaptureRepository` fetches existing metadata IDs in bounded batches before upserting, avoiding repeated scans of pending objects during large imports.

`ClipboardRetentionService` is opt-in and uses recoverable trash. Tasks, reminders, organized/pinned captures, named snippets, shelf items and explicitly kept Inbox items are protected. Eligibility is rechecked after asynchronous preview/index cancellation, including a live set of recoverable capture-draft IDs supplied by `AppState`. The service owns a one-way shutdown boundary: stopped or suspended cleanup cannot commit another trash operation, and `ApplicationCoordinator` stops it during teardown. Default Never does not silently clear existing settings errors.

## Native interface

The board shell selects a feature screen. Inbox collects unfiled/unprocessed captures; Today plans deliberate work independently of deadlines and reminders; Workspace shares optional project context across Library, Clipboard, Shelf and Notes. Activity retains the daily receipt feed and weekly history with its previous task-carryover behavior. Detail, note/task editors, Search, Recently Deleted and Settings have separate files.

`BoardView` owns labeled main tabs, persistent search, a truthful Add menu and a More menu. Day/Week controls and the calendar remain within the timeline. General search resets to the complete archive and clears stale type filters. Matching records appear by default; nearby same-day context is an explicit toggle. Global shortcuts register specific Carbon hotkeys for Search and Save clipboard, optional full-screen/recording actions and configured project destinations. They validate conflicts and unregister during shutdown; they do not monitor general typing. Quiet mode suppresses automatic confirmations and idle peeks and bypasses the opening transformation.

Clipboard and screenshot capture have independent preferences and generation guards. The shared Pause stops both selected sources. Missing screenshot permission does not stop clipboard monitoring; toggling one source does not cancel the other's pending work. Legacy combined preferences migrate to both sources without changing the user's prior enabled state.

User removal moves a capture to Recently Deleted and cancels reminders while retaining metadata and owned files. Trash/restore replace canonical objects so stale service callbacks cannot mutate a returned capture. Explicit permanent deletion retains the established journaled cleanup. Backup serializes active and trashed snapshots plus their owned files into a checksummed `.dabinbackup` directory, excluding preferences and the live database. Restore validates all metadata, file paths and hashes before copying, rejects conflicting records/files, and commits metadata in one transaction. Rollback removes only files whose containment, identity and hash still match the restore's own writes; modified paths are preserved and reported.

Day and Week export documents are built directly from the complete store by immutable receipt day, independent of the visible filter and task carryover presentation. A week is a fixed seven-date local-calendar range ending on the displayed range date; it neither duplicates carried tasks nor imports actions from another stored day. Each copy/download pair uses the same document bytes. Clipboard, save-panel and file-writing effects remain behind an injected action controller so tests use private or in-memory destinations.

Panel geometry is expressed in macOS points. Daily/Week transitions respect the selected screen and keep the compact header anchored. Image/document previews fit their bounds; PDF pages use the native PDFKit view. Visual QA records logical size and actual backing pixels, including real 2× Retina rendering; it does not upscale a 1× screenshot and call it Retina.

Camera-island detection is geometric and local. `CornerGeometry` combines `NSScreen.safeAreaInsets` with `auxiliaryTopLeftArea` and `auxiliaryTopRightArea`; a valid top inset and the gap between the two auxiliary regions identify the camera island. The robot is centered below that gap and enters from the top. If a screen does not expose that geometry, the Island preference resolves to the selected external-display corner, which defaults to top right.

The transient robot is a native AppKit/Core Animation character, separate from capture storage and window ownership. `RobotMotionState` reduces reveal, hover, accepted-drag, saving and result events with a fixed priority. `RobotCharacterView` applies independent transforms to the body, face, eyes, lid, arms, intake and shadow, and cancels ambient animation when hidden. When macOS Reduce Motion is enabled, expressions update without positional, scaling, rotating, repeated or keyframed movement.

## Saved task detail ownership

`DetailScreen` routes saved tasks and captures opened from Tasks
(`primaryBoardRoute == .reminders`) to `TaskDetailContent`. One outer scroll view
contains the title, fitted source preview, comments, reminder, plan, attachments
and source details. `TaskTitleField` owns the native wrapping field editor,
selection and focus; the existing `CaptureDraft` owns edits and validation.
Generated attachment filenames can appear as an empty naming prompt without
changing the saved title. Long source text starts with a bounded excerpt and
offers explicit full-text reading and copying.

Reminder-only follow-ups use a read-only heading and keep their original kind.
`AppState.completeFollowUp` clears the reminder without setting task conversion
or completion fields. Editable task titles, planning, focus and task attachments
are gated by `capture.isTask`; choosing this presentation is not a domain change.
Ordinary reminder-free attachments do not show a follow-up completion control.
The local completion indicator appears only after this view successfully clears
an existing reminder; `completedFollowUpHere` is presentation state.

Task sections opt into `TaskOptionalDetails.preservesContent`. Collapsing keeps
their native editors and comment Undo receipt mounted while removing layout,
interaction and accessibility exposure. `CaptureDraft.taskDetailExpandedSections`
retains the session's disclosure choices outside the view lifetime; it is
presentation state, not archived content. Native `workspaceZoomItem` markers on
the title, preview, sections and attachments supply stable identities to
`WorkspaceScrollHistory`. SwiftUI `.id` alone does not provide these anchors.

`TaskAttachmentPreview` fits inline image/PDF content and keeps native media
input from competing with task scrolling. Its bottom-right action opens
`TaskMediaFullScreenPresenter`, which owns one screen-sized reader, its display
observer and return-window reference. The reader uses validated managed files,
and a passive native marker identifies the actual preview-host window. Both
initial opening and re-showing activate DaBin before making the reader key;
the nonactivating workspace may be usable while another app owns focus. Reader
placement and return focus use that host, including after a display move.
The media surface retains
bounded image decoding and fitted PDF page navigation. Close, Escape and
Command-W release its content and observer; opening the original dismisses the
reader first. Task navigation closes it without restoring focus. This reader
does not change the task draft or workspace zoom. Non-task detail opened outside
Tasks and the explicit Extended View retain their existing reader owners.

The build-151 correction also removes a redundant accessibility-label override
from the selectable filename in the separate Captions reader. The original
recursion stack does not alone establish the precise cause. Current-source
fictional external accessibility and corrected installed image/full-screen
smoke checks now pass, separately from the native regression suite. Their exact
scope and retained original failure belong to the
[task-redesign report](../docs/qa/task-redesign-2026-11-03/REPORT.txt).

The corresponding regression fixtures are `CaptureDetailNavigationTests`,
`TaskPlanInteractionTests`, `DetailPreviewInteractionTests`,
`CardDeletionInteractionTests` and `CaptureDetailReadabilityTests`. These describe
coverage responsibilities; current runtime acceptance belongs to the exact QA
report and frozen source inputs.

## Candidate 0.4.84 reader and interaction ownership

These source boundaries are qualified through the [central report](../docs/qa/production-ready-2026-10-17/REPORT.txt). `CaptureExtendedCanvas` chooses media surfaces and hosts the reader. The dedicated `CaptureTextReader` coordinator owns native selectable text, pending layout requests and the reading-anchor, scroll and selection lifecycle; `CaptureZoomState` owns preview scale, font, pan, reading origin and selection. Mounted readers retain font-input observation tokens, held weakly by the model and released on owner replacement or teardown. The window controller owns coupled window geometry.

`CaptureTextSource` compares exact UTF-8 so canonically equivalent but differently spelled text still reaches the existing native view. TextKit 2 owns document geometry: each new source resolves its initial full native extent, while later zoom uses native viewport layout and preserves the visible character. This does not promise a globally exact scrollbar at every intermediate zoom. Complete text, native selection and reading anchors must survive resize, fit, zoom and return navigation.

`WorkspaceZoomSettings.isZoomEnabled` is the persistent app-wide input switch; `isEnabled` keeps the separate workspace preference. Preview states subscribe to the shared master through `AppState.captureZoomState(for:)`. Disabling holds the current scale, gates magnification at model and native input boundaries, and keeps Fit, reset and ordinary reading available. Settings exposes this control first in Access. `BuddyActionFlow` measures each wrapping row and centers controls vertically within it, so short metadata and full-height buttons share the same center line.

Pinch input adds signed movement against the scale at gesture start, using the current bounded scale on each event so reversing at a limit responds immediately. Zero-motion events preserve Fit and final movement applies before ownership ends. `WorkspaceInputController` retains the exact admitted preview view across boundary crossings and caches the terminal event for exactly-once delivery. `WorkspaceZoomWindowRendering` coalesces live gesture frames onto the next main-queue turn and flushes the final frame before releasing gesture ownership. Its pending request is explicitly main-actor isolated; deferred content layout is re-invalidated on commit or cancellation. AppKit draws on its next display pass, and performance fixtures include the applied native frame in their timing boundary. Quick Look retains a stable logical surface size through custom zoom, rebasing it on Fit. A user's next native scroll cancels pending post-zoom anchor corrections in both table and lazy-grid viewports.

`ExplorerViewport` separately protects the current reading position during incoming captures. It captures a stable row identity and vertical offset, then follows bounded native row-height settling. Geometry ownership uses the outer scroll view, window size and clip height: a vertical scrollbar gutter may change clip width without constituting a user resize. Real outer geometry changes, user input, navigation and zoom still cancel this protection. The existing 600 ms expiry and deferred, coalesced restoration keep it from taking over normal scrolling.

`ProjectWorkspaceCard` retains visible native controls and FocusState ownership. The selector handles admitted Space key-down once; project actions resolve modifiers from the actual current input event. `WorkspaceZoomViewport` owns identity/neighbor history and bounded post-layout restoration. Typed project/type/date navigation changes invalidate old callbacks and re-arm the existing clamped history path; zoom column reflow keeps its live focal anchor until settling completes. `SearchTextIndex` remains responsible for exact normalized text and original snippets; any bounded previous-line acceleration must retain the canonical Set and complete oversized lines.

## Build and release

The local build emits an ARM64 `.app` with resources in `Contents/Resources` and bundled executables in `Contents/Helpers`. Debug symbols stay outside the application bundle. The optimized local Release build remains ad-hoc signed until a developer identity is supplied; optimization and local signature validity do not establish App Store distribution readiness.

The shared inventory feeds build, tests and the generated Xcode project. QA retains source/configuration fingerprints, per-suite logs, partial checkpoints and explicit failure/timeout results. An opt-in private fixture-root adapter modifies only copied wrapper temporary-directory expressions, records wrapper/adapter hashes, verifies the actual root, and isolates its executable caches. It does not change production temporary-file behavior or qualify default-temp resource performance. Strict zoom statistics use nearest-rank p95 with unchanged workloads and limits. See `QA_RESULTS.md` for the exact tested revision and environment and `APP_STORE_READINESS.md` for distribution gates.

Normal build and native QA compilation retain Swift 5 language mode with warnings treated as errors. The mandatory selected-ownership guard runs before native QA compilation and before the separate opt-in `audit_concurrency.py` lane. That lane typechecks every main-app source, including the entry point, with complete strict-concurrency checking and requires zero retained warning/error headers as well as a successful exit and unchanged inputs. These are separate receipts: an ordinary compile is not a strict-audit pass, and a zero-diagnostic Swift 5 strict audit is not a Swift 6 migration. The ownership guard enforces the declared policy/storage/helper contracts; it does not turn the single app module into compiler-enforced layers or prove runtime race freedom.

Minimum deployment target is macOS 14; there is no claim of Intel support. The [architecture completion record](../docs/qa/architecture-finish-2026-11-30/REPORT.md) owns the current source-bound campaign and its exact validation/delivery scope. The [build 218 release record](../docs/qa/release-218/REPORT.md) documents that earlier delivered artifact's source, functional evidence and failed large-archive zoom budget. The working tree already declared **0.4.108 (224)** before the architecture work and contained changes after 218; historical receipts do not qualify newer edits. Older build-number sections below retain feature history. Older supported macOS versions, minimum hardware, mixed displays and battery use remain separate runtime qualifications.


## Robot lifecycle and application frame

`RobotLifecycle` is a value reducer with generation-tagged transitions. Capture
phases, opening, closing, display changes and interruption have explicit endpoints.
An open request wins over a capture or a pending close. Old callbacks cannot
complete a newer transition. `CornerController` coordinates the interactive robot,
app panel and capture presenter; shutdown cancels immediately.

`AutoCaptureRobotCelebration` holds the ten-style shuffled deck, recent-three
exclusion, timing, generic token paths and Reduce Motion sequence.
`RobotCharacterView` renders those definitions with native vector CALayers.
`AutoCaptureRobotPresenter` is a nonactivating, click-through panel on the primary
display. It uses bounded counters rather than a capture-object queue and buffers
feedback during an open app view. No captured content enters these layers.

`RobotAppFrameView` wraps the existing `DailyCaptureHostingView`. Reserved chrome
adds 20 points of width and 50 of height while leaving the established content
width unchanged. During transformation the native panel temporarily covers both
source and destination; the real content stays mounted at its final layout size.
GPU transforms, reveal masks and opacity provide the transition, after which the
normal panel frame is restored. Header drag, paste/drop, filters and previews keep
the same hosting view and state. The controller's existing 10 Hz pointer tick feeds
clamped, eased gaze only while the board is visible; no new continuous render loop
is started. Reduce Motion disables gaze/blink motion and uses a short fade.

The screenshot monitor waits for a stable local file and successful archive save
before asking for feedback. Native panels use `sharingType = .none`, but that flag
is not a universal exclusion contract for all macOS screenshot/recording APIs.
DaBin does not initiate the user's system screenshot and has no public signal that
can hide an already visible robot before every external screenshot. Hardware notch
geometry uses safe-area and auxiliary menu-bar regions rather than device names.

## Shared recovery and note policies in build 139

`LocalMetadataReader` opens one regular-file descriptor, rejects oversized data
before buffering and checks identity and timestamps after bounded reads. Drafts,
workspace state, management receipts/checksums and backup metadata keep their own
existing byte budgets and error messages. The fifth caller,
`ClipboardRetentionService`, applies its 65,536-byte settings limit before
decoding; rejected settings keep cleanup off and prevent preference writes from
overwriting that original. Exact-limit, one-byte-over, sparse-file and link
regressions live in `ClipboardRetentionTests`; the current QA campaign records
which source inputs their passes qualify.
`WorkspaceStore.readStoredSnapshot`
returns the validated snapshot and the exact bytes decoded together; backup merge
and rollback use that same pair rather than reopening a different document.

`ProjectWorkspaceExport.notePasteboardWriter` and `noteItemProvider` own rich-note
transfer representations for visible Copy, native keyboard Copy and drag. Views
choose selection/order, while the transfer module preserves authored RTFD and a
plain text alternative. `RichNoteEditorSession.load` distinguishes an exact
autosave echo from a document replacement: only the latter clears stale native
Undo ranges. Extended task reading reuses the existing primary attachment and
live task-text policies instead of defining another version of that behavior.

## Robot placement and action ownership in build 141

`RobotPlacementPolicy` resolves allowed targets from the stored home, external
corner, and display facts. It is independent of AppKit so synthetic built-in,
external, and absent-island cases are covered without specific hardware.
`RobotPlacementSettings` adapts live `NSScreen` or presenter screen values to this
policy. Existing stored home values remain valid; Both is an additional choice.

`ApplicationCoordinator` injects one target provider into capture and reminder
presenters. `CornerController` uses the same settings for hover, keyboard,
recording and display changes. Presenters relocate active layers and preserve
receipt counts and clocks when placement changes. Board suspension and pointer
interaction suspension are separate ownership conditions, so ending an
interaction cannot display another robot over the open workspace.

`RobotCharacterView` updates semantic motion state before selecting layer work.
Incidental pointer changes update gaze without replaying result animations.
A new action cancels prior tracks from their displayed pose; expression and gaze
compose into one eye transform. `RobotView` owns the feedback badge lifetime and
cancels its stale timer on a new save, drag or hide. Neither change adds a timer.

Island mirroring belongs to the renderer's artwork layer, composed with its
layout scale. AppKit owns the NSView backing-layer geometry and can reset a
transform placed there during frame/layout changes. Keeping the mirror inside
the artwork preserves the left-side approach and retreat direction.

## Optional voice captions (build 161)

Audio recording and speech processing have separate lifetimes. `VoiceAudioRecorder` owns the two audio sources, bounded PCM tracks, pauses, interruption handling and streamed mix. `VoicePendingArchive` retains an owned destination receipt until `VoiceRecordingCoordinator` finishes the normal journalled `CaptureStore` import. Hiding the controls does not own or cancel the recording. Ordinary quit/direct disposal uses the shared admitted save-and-cleanup boundary; the final process-termination fallback cannot await saving and retains written recovery material instead. Interrupted-session recovery does not reopen input devices.

The recording sheet hands off to `CompactRecordingWindow` after AppKit detaches the sheet. `CornerController` collapses the board and owns the separate floating panel. Only the timer observes the half-second display clock. Both editors share a session draft. Its first nonblank input samples the audio writer’s active duration, so pausing and moving between windows preserve the original playback position. Accepted comments are written atomically to the recovery receipt before the field clears. Memos use optional `memoComments` metadata and promotion moves it into the meeting’s notes. The two lists are mutually exclusive.

Voice metadata lives on an ordinary file capture, with schema 12 only for voice records. Task conversion and organization continue to operate on that same capture. Transcripts populate `indexedText` and survive the same backup/restore and Recently Deleted paths. Ordinary schema-11 records are unchanged. A recording receipt UUID deduplicates a recovery retry.

`VoiceTranscriptionController` serializes optional model jobs. `VoiceTranscriptionService` uses a short-lived `DaBinVoiceHelper` subprocess with a bounded JSON protocol and exact-process cancellation. `VoiceTools` pins FluidAudio, model revisions and download checksums. Only explicit setup permits network downloads; inference is local. Model weights never enter the app bundle or archive backup. The helper inherits the parent sandbox and exits after each operation. See the [feature record](../docs/qa/voice-captions-2026-11-09/IMPLEMENTATION.md) for flows, limits and qualification.

## One-way reMarkable notebooks (build 174)

`ReMarkableLibrary` discovers only supported notebook metadata and PDF/image exports inside a user-selected folder. `ReMarkableInk` decodes bounded handwritten v5/v6 scenes locally; unsupported visual features fail with a PDF-export instruction. File paths, page counts, input bytes, stroke points and rendered output are bounded. The adapter never writes to the source library or uses a reMarkable account. Paper templates currently render on plain paper with an explicit warning.

`ReMarkableSyncController` owns a read-only security-scoped bookmark, an event-driven folder observer and a cancellable utility worker. Construction is inert; `ApplicationCoordinator.start()` restores the optional connection. Notebook IDs are scoped to their library and reconciled through an atomic manifest. Repeated syncs refresh the same capture, retaining its original day, task state, project, comments and custom title. Missing source files do not remove saved copies. Deleted DaBin captures remain suppressed by manifest tombstones.

`CaptureStore.replaceReMarkablePDF` uses a new versioned original and a recovery receipt before changing the metadata pointer. Original bytes stay recoverable until the pointer commits. Startup resolves interrupted replacements before archive maintenance. Preview and text-index workers are canceled before replacement and restarted against the new URL. Source deletion, disconnect and cancellation never propagate a delete into the companion.

`ReMarkableSettingsSection` lives in Settings → Storage. Folder access is explicit, existing copies survive Disconnect, and normal reMarkable cloud synchronization remains the companion's responsibility. Backups retain the imported PDF captures; they exclude access bookmarks and sync manifests. Restore disconnects the bridge, and the user chooses whether to reconnect. `ReMarkableLibraryTests`, `ReMarkableSyncTests`, `ReMarkableSafetyTests` and `ReMarkableSettingsTests` cover these boundaries with fictional data.


## Meeting action tasks

MeetingTaskCreation owns validation and task creation. Recap actions store their own UUID in AssistanceTaskOrigin.meetingActionID. Linked tasks are resolved with one archive pass, so two commitments that share an evidence sentence remain independent. For older tasks and regenerated drafts, the fallback compares title, evidence and owner and consumes each match once. Deleted tasks are excluded. User-written tasks from a summary validate the current summary and preserve the source recording and project. The UI never creates tasks without a user action.

## Local meeting context

`MeetingContextSnapshot` takes a bounded immutable snapshot of one named project's existing archive records and saved notes. It excludes the current capture, unrelated/unfiled projects, archived/deleted records and later captures; voice sources use the corrected transcript or original timed segments, never generated recaps. Source text is capped at 64 KiB per record and 96 captures plus project notes.

`MeetingContextIndex` builds at most 4,096 local text passages on a utility task. Keyword ranking can be augmented with installed NaturalLanguage sentence embeddings; there is no download or remote backend. Each model section receives at most four excerpts within a 1,600-byte background budget. Vectors and the index live only for the request. Structured JSON separates historical context, a user brief and notes from numbered current transcript evidence.

`MeetingAssistant` validates both the meeting and every supplied source revision before committing a recap. Background excerpts, local source identifiers and digests remain with the recap (at most twelve); changed/deleted sources are labeled when inspected. Source changes during generation withhold the candidate. Old meeting metadata decodes without migration and defaults to transcript-only scope. New recording receipts preserve the context choice and brief through recovery. Recording-time retrieval uses topic comments and does not compete with capture by starting generative inference. The architecture guard rejects direct networking/browser/process and legacy cloud-capable speech dependencies in Meeting modules.
