# DaBin product and R&D handoff for Dot

Prepared for Dot on 5 November 2026. Owner: Roey Libfeld. Baseline: **DaBin 0.4.101, build 157**, for Apple Silicon Macs running macOS 14 or later.

Your job is to learn how DaBin works, identify where people struggle, and recommend focused improvements that make it a more useful desktop companion. Start with the product people have today. Preserve its capabilities and local-data promise while making common actions easier to understand and complete.

## Start with the correct version

The installed app at `~/Applications/DaBin.app` reports 0.4.101 (157). Its exact build source is the frozen `repair-157-2026-11-03/candidate11-source/native` snapshot. The editable repository is `git-restore-2026-10-12/source`; its Git HEAD is older than the working source. Do not treat HEAD, the workspace root, a historical prototype, or the newest-looking README paragraph as the delivered product.

The source audit for this handoff found no differences between the frozen snapshot and the editable repository's 191 files under `native/Sources` and `native/Resources`. That is source parity, not a new full runtime test.

Build 157 was submitted to Apple on **4 November 2026 at 10:11 AM Jerusalem time**. The last verified status was **Waiting for Review**, with manual release selected. This is a dated receipt, not a fresh check of Apple's status on 5 November. It does not mean Apple has approved or publicly released the app. [E1–E4]

There are unresolved performance and physical-device qualification items. Use the evidence distinctions below; “production grade” remains a goal rather than a completed qualification.

## Product purpose and audience

DaBin is a native Mac workspace for **save → find → act**. It keeps useful material close to the work it supports: a copied idea, a reference image, a PDF, a client link, a task, or project notes. Its robot is a quick access point and a source of state feedback.

A freelancer managing several projects is a useful starting research persona, not a validated exclusive target market. Other plausible users include designers, researchers, writers and people who repeatedly collect reference material while working. Validate their needs before narrowing positioning.

The owner's commitments are clear:

- Completely free, with no ads, subscriptions or in-app purchases.
- Captures, project notes, tasks and search are stored and processed locally.
- No account, developer analytics, cloud sync or external AI service in the app.
- A lightweight native companion that remains useful in a compact window and across displays.
- Improve clarity without removing functionality. Prefer a bounded change with an observable benefit over another broad redesign.

Do not describe DaBin as never using the network. Optional website previews contact saved websites; direct-distribution builds have an explicit update check. App Store builds use Store updates. Exports or backups placed in a folder managed by a sync service can be uploaded by that service. [E5]

## Learn the vocabulary before changing the interface

| Term | Meaning in DaBin |
| --- | --- |
| Capture | A saved receipt of text, a link, an image, a document or another supported file. It has an identity and an original capture date. |
| Captions | The product's label for its capture browsing surface. It does not mean subtitles or transcription. |
| Task | Work attached to a capture or created as a task. Converting an image into a task preserves the image and its preview. Task status is independent of the original content type. |
| Capture date | When the item entered DaBin. Planning or completing a task must not rewrite it or duplicate the capture across days. |
| Planned work and deadline | Editable task scheduling. These are separate from capture date and reminder time. |
| Reminder | A scheduled local notification associated with an item. Permission is requested when the user saves a reminder. |
| Focus timer | A timer the user starts for a task. A timer finishing does not mark that task completed. |
| Project | An organizational home for captures, tasks and a rich notebook. All projects is a viewing scope; Unfiled is work without a named project. |
| Shelf | Membership in a collection of saved captures held for later use. Removing an item from Shelf can keep the capture. |
| Snippet | Saved reusable content with a name or alias; it is not an AI-generated response. |
| Original | Be precise: DaBin's preserved file copy, a remembered external source location, a saved URL and a generated preview are different things. |
| Archive | Can mean the local storage system or the UI action that hides a card/project from active views. Neither means a cloud copy. |
| Recently Deleted | Recoverable removal, separate from archive and from permanent deletion. |
| Record | Optional monitoring of later clipboard changes and/or new images in an authorized folder. It is not microphone or live-screen recording. |

## Main navigation and interaction contract

The primary tabs are **Projects, Tasks and Captions**. They share a stable header region with the logo, Record, project selector, New task (+), Settings, Export and manage, expand and close. Long project names truncate within available space. Search stays above the primary tabs; tab-specific controls belong below them. Search's placeholder is **Search everything saved in DaBin**. [S1]

Compact operation is an explicit evaluation requirement: verify the current 400-point minimum window width with long project names, persistent Search/header controls and usable selection. The owner's request for some 400-pixel-wide screenshot presentations is a separate output requirement; Retina pixels and macOS layout points are not interchangeable.

Keep these behaviors intact:

- A project or tab change must not make the common controls jump around or lose unfinished work.
- Search must accept ordinary keyboard input and paste from every supported entry path, including Captions Day and Week.
- Card selection belongs at the **upper left**. Removing the item-count/Select all strip did not revoke individual selection, range selection, keyboard selection or bulk actions.
- Previewable files should lead with their preview. Generated filenames such as “pasted image” are metadata, not useful task headings.
- Closing or tucking away the workspace is different from quitting the app. Menu-bar access and the configured robot reveal remain important recovery paths.
- Double-clicking the robot head in the open workspace tucks it away using its existing companion return behavior.
- Standard text editing must keep priority over board shortcuts when an editor has focus. For example, Command-A selects text in an editor and visible cards in the appropriate focused collection.

The owner has repeatedly requested these behaviors after regressions. They are product constraints, not optional styling preferences.

## Feature map for the current build

| Area | Current capabilities | Boundaries and details to investigate |
| --- | --- | --- |
| Manual capture | Paste text/links; drop supported files and images; import with native file selection; paste or drop through the robot; create a task through +. | Manual actions remain useful while automatic capture is paused. Preserve each saved original. Ordinary imports do not imply whole-folder ingestion. |
| Captions Day and Week | Browse saved items by capture date; filter types; open previews/details; expand grouped content; select and act on cards. | Week is receipt history: a trailing seven-day selection or 1–7 chosen past/present dates, including nonconsecutive dates; empty columns are hidden. Each capture belongs to its original day once. Task planning must not manufacture repeated capture cards. The old inline “An idea/task for project…” composer has been removed. |
| Automatic capture | Clipboard and screenshot-folder channels can be enabled independently; Record/Pause; chosen screenshot folder; excluded applications; visible monitoring feedback. | Both channels start off. Starting monitoring establishes a baseline rather than importing existing clipboard/folder content. Source-app attribution and sensitive markers are best effort. |
| Automatic feed | Saves include origin and available source-app information. Four or more successful automatic actions in an hour can be grouped in Captions Day. | An action can contain several items. Grouping must not invent duplicate saved records. |
| Tasks | Today, Upcoming and Completed; standalone or converted tasks; title/content editing; checklists; comments; priority; work date/time; deadlines; recurrence; reminders; completion; focus timer. | Undated tasks appear in Today; overdue/past-planned work can appear under Needs another look. Recurrence includes daily, weekdays, weekly and monthly. The current Tasks surface does **not** expose the previously requested weekly deadline view. Do not confuse Captions Week with a task planner. |
| Task reading | One outer reading page, wrapping title, fitted attachments, comments/reminder/planning below the main content. Images and PDFs have a lower-right full-screen action. | Avoid nested scrolling and filename-first presentation. Preserve edits and reading position when entering and leaving full screen. |
| Projects | Project filtering and cards; create, rename, archive/restore, move contents, remove a project while keeping work, or recoverably delete contents through the appropriate action. | Manage projects opens inside DaBin. It is available below New project and through management/storage actions. Archiving must not demand that the user first change drafts. |
| Project views | Explorer, Clipboard, Shelf and Notes. Explorer filters include All, Files, Captures & notes, Links and Tasks. | Clipboard and Shelf are also reachable through the project actions menu. A selected project and the capture destination are related state, but a search query must not silently change where new material is saved. |
| Clipboard and snippets | Recent copied content; named reusable text/link snippets at Projects → Clipboard → Snippets; combinations of project, date, type, origin and source filters; plain-text copy. | Snippets refer to saved items rather than creating duplicate captures. Clipboard history is not equivalent to monitoring every keystroke. Copying does not simulate typing or provide system-wide text expansion. |
| Shelf | Add saved captures or import new material; collect items; copy/reveal saved files; remove Shelf membership; export a collection ZIP. | Removing membership keeps the capture. Shelf ZIP can include the selected project's whole shelf even if a filter hides some items; make that scope clear. A collection ZIP is not a backup. |
| Project notes | Native rich text, headings, fonts, lists, colors/highlighting, links, alignment/indentation, Undo/Redo, Find, inline images/files and inserted drawings. Autosave, retry after a failed save, editable export and saved note/task copies. | One notebook per project plus an unfiled notebook. It is an editable document with inline attachments, not an unlimited spatial canvas. Preserve unsaved rich content after errors. |
| Global search | Saved text, project notes, snippet aliases, and text recognized locally in supported images/PDFs/documents; project/type/source/date refinements. | Searches DaBin's saved material, not the entire Mac. Indexing may be pending, partial or failed for large/unsupported content. No semantic or external AI search is promised. |
| Media reading | Local previews, image/PDF full-screen reading, document reading, magnification where enabled, Fit/Reset and page/scroll controls as applicable. | Supported formats vary; use a file fallback when no preview exists. Full-screen task reading is distinct from expanding the workspace. |
| Originals and reuse | Copy, Show original, saved-file/folder actions and native content drag for applicable cards/details. | Saved-file actions generally refer to DaBin's preserved copy. A URL opens the browser. Physical external drag delivery on the corrected build still needs qualification. |
| Bulk management | Multi-select supported cards; copy, export, archive, delete; archive restoration and Recently Deleted. | Keep native focus, selection and editor behavior. Destructive actions have different consequences from reversible organization. |
| Export | Day/week export as plain text; selection/project/Shelf exports as ZIP; note PDF copies and editable RTFD; saved-file reuse. | Each action has a scope and format. Verify what is selected versus what a whole-day/week/project action includes. Do not call every export a full-fidelity backup. |
| Backup and recovery | Local `.dabinbackup` packages, checksummed restore, preserved originals, recoverable removal and interrupted-operation recovery. | Restore adds missing work and preserves identical records; conflicting metadata/files stop rather than silently overwrite current work. Preferences and grants are not the same as archive data. |
| Robot | Corners, Camera island or Both; configurable external-display corner; recording project sign; saved-item feedback; task-timer alarm; quiet/reduced-motion behavior. | Both means reveal at the approached location, not two robots at once. Displays without a camera island use a corner. Recording feedback must not look like the timer alarm. |
| Settings | Capture, Buddy, Appearance, Access, Storage and Privacy; tutorial; keyboard access; theme/dark mode/tooltips/opacity; zoom controls; local data/index controls. | Enable zoom can disable magnification while retaining ordinary scrolling and navigation. There are separate workspace-zoom and resize-with-zoom choices. Respect macOS accessibility preferences. |
| Clipboard cleanup | Optional retention and Clear unfiled copies; recoverable removal for eligible inactive automatic copies. | Tasks, reminders, pinned items, snippets, project resources, shelf items and other protected captures are excluded. Recently Deleted has no automatic expiry. |

This is a source-backed capability map, not a claim that every flow has passed fresh end-to-end testing on build 157. Use the checklist and evidence status to guide actual observation. [S1–S10]

Additional distinctions: `.ai` support means **Adobe Illustrator files**, not an AI assistant. Archived projects remain searchable, but their notes must be restored before editing. Moving all contents requires an existing active destination, merges applicable notes and leaves the source project empty. Remove project moves its work to Unfiled; Delete project and contents sends it to Recently Deleted. Project archive and individual-card archive are separate: restore the project first, then explicitly archived children as needed. External original files remain untouched by these removal actions.

Useful defaults: Command-O opens DaBin, Command-K opens Search, Command-Shift-V focuses the robot for paste, Command-comma opens Settings, and Command-Shift-D opens Tasks. Configurable global defaults include Control-Option-K for Search, Control-Option-V for saving the clipboard, Control-Option-F for expand/restore, and Control-Option-R for recording. Check the actual Access settings before assuming defaults are still assigned. Command-bracket navigation and native editing shortcuts should respect focused text editors. [S1, S10]

## Three core journeys to learn first

Use fictional data in an isolated test archive or an explicitly approved demo workspace. Suggested projects: **Client website**, **Research article** and **Portfolio refresh**. Use a small screenshot, a two-page PDF, a text brief and a harmless public link. Include one long title and one duplicate filename. Keep real customer captures out of recordings and shared reports.

### 1 Capture something and retrieve it later

1. Open DaBin through its menu-bar item or the configured robot location.
2. Choose a project. Paste a distinctive text phrase; import or drop an image and a PDF.
3. Confirm saved content and previews, then leave and return to the workspace.
4. Browse Captions Day and Week. Check that each capture appears once on its actual capture date.
5. Search the distinctive phrase; then search text visible inside the supported image/PDF after indexing completes. Change and clear refinements.
6. Open the result and use Copy or Show original. Return without losing the expected search context.

Success means the user trusts that the item was saved, recognizes it, retrieves the correct item and can reuse it. Investigate unclear save feedback, filters that hide results, keyboard-focus failures, duplicate dates and confusing “original” terminology.

### 2 Turn a reference into finished work

1. Convert the saved screenshot or PDF into a task. Keep its preview and preserved content.
2. Give it a meaningful title, checklist and deadline. Add a comment and, separately, a reminder.
3. Confirm where it appears in Today or Upcoming and within its project. Compare capture date, work planning, deadline and reminder time.
4. Read its image/PDF full screen, then use Escape/Close to return to the same task context.
5. Start and end a short focus timer. Observe its alarm separately from recording feedback. Completing the timer must not complete the task.
6. Complete the task and find it under Completed. Check reopening/editing behavior and source-content preservation.

Success means the task feels like the work itself, not a form to fill out. Comments and planning should support the main content. A weekly deadline planner remains a requested improvement to investigate, not a current step to assume exists.

### 3 Organize and hand off a project

1. Create a project and collect mixed content. Reuse a snippet and put reference material on the Shelf.
2. Write a project note with a heading, checklist, inline image and small drawing. Navigate away and back to verify persistence.
3. Copy/export selected items; export the note as editable RTFD or a PDF copy. Compare these outputs with a collection ZIP.
4. Rename the project and move its contents to another project. Check notes, task attachments and organization as well as ordinary cards.
5. Archive and restore the project. Check that drafts do not create an artificial prerequisite.
6. Move a disposable sample card to Recently Deleted and restore it. Separately explain what permanent deletion would do; do not use personal data for that test.
7. Create and verify a local backup in an isolated scenario. Test restore conflict handling without replacing the user's real archive.

Success means organization remains reversible and the user understands exactly what an export, archive, removal, backup and restore will affect.

## Automatic capture and robot learning session

After manual capture is understood, enable one channel at a time in a fictional-data session. Start with a known clipboard baseline and an empty dedicated screenshot folder. Confirm only later changes are considered. Copy a new phrase from another app, then copy text inside DaBin: the latter must not create a new automatic capture. Explicit manual Paste remains available.

Select a named project and observe the recording project sign. Pause and resume; confirm the indicator and actual monitoring agree. Test the corner, camera-island and Both choices, then an external display's preferred corner. Open and tuck away the workspace. Record interruptions such as sleep/wake, display disconnect and a task timer finishing during recording as separate scenarios.

Do not infer safety solely from an excluded-app name. Source detection and voluntary sensitive-clipboard markers can be incomplete. Pause monitoring before handling content that should not be captured. [E5, S2, S8]

## Notes and storage limits that shape the product

The current rich notebook has bounded resources: about **1 MB of text**, **16 MiB of encoded rich content**, **32 attachments**, image imports downsampled to a maximum dimension of **2400 pixels**, and a combined **16 million eight-bit image pixel-equivalent** budget. These are product constraints, not defects by themselves. Clear recovery and guidance matter more than pretending every file will fit. [S5]

Notes' Checklist formatting inserts a `☐` text prefix. It is not the same stateful completion control as a task checklist; do not promise interactive notebook checkboxes without verifying a later implementation.

The archive uses immutable saved receipts, a Core Data metadata store, preserved file copies, local previews and readable projections. Workspace organization and notebooks live in `Workspace.json`. Generated previews can be rebuilt; originals and unsaved authored notes must not be treated as disposable caches.

Saved archive data and backups are not separately encrypted by DaBin. Mac account/disk protections apply. A bounded temporary search cache uses Apple CryptoKit and a memory-only key; that does not mean the entire archive is encrypted. Restores and upgrades require source-aware verification. Do not recommend downgrading an archive after a newer format has written it. [E5, S6]

The public support site is separate from the local app. It currently offers **dabinsupport@gmail.com**. The owner approved that dedicated email as a temporary contact route. Google Form delivery is still inactive; do not claim a working form or forward customer data to a new service without the relevant authorization.

## Product principles that should govern proposals

1. **Preserve trust in saved work.** Clear success/failure state, original preservation, recoverability and honest scope come before visual polish.
2. **Keep common controls stable.** Search, project context and navigation should not disappear or move unexpectedly.
3. **Make saved material recognizable.** Preserve image/document previews through task conversion. Avoid generated filenames as primary labels.
4. **Reduce visible complexity without removing capability.** Use progressive disclosure and clear action placement. The owner previously rejected overly broad changes and requested a rollback.
5. **Treat the robot as part of the interaction.** Its location, feedback and animations must correspond to user actions and respect quiet/reduced-motion preferences.
6. **Protect native interaction.** Typing, text selection, keyboard commands, drag/drop, focus, scrolling and multi-display movement must work together.
7. **Keep the local and free promises explicit.** New telemetry, cloud services, accounts, AI integrations or monetization are product decisions, not implementation conveniences.
8. **Write about functions and benefits.** Fictional project names belong in demo data, not product positioning.

## Evidence and current risks

Use four labels in Dot's backlog: **reproduced defect**, **historical regression**, **unverified behavior**, and **requested capability not exposed**. Do not turn source support, an automated payload check, a local ad-hoc build, a signed upload and a successful physical workflow into interchangeable evidence.

The exact C11 follow-up passed three affected suites: Project workspace, native Search input and workspace zoom behavior. Nine earlier C9 functional suite passes are separately attributed where the source delta permits it. Store-mode and sandbox receipts also exist. These are scoped cohorts, not one fresh full 149-suite C11 pass. [E2]

The current report records 12 distinct functional suites across C9/C11, 17 selected Store suites, 31 isolated sandbox checks and fresh local Release SearchInput coverage. The sandbox fixture is ad-hoc signed; it does not qualify distributed-app file grants or real cross-application drops. Internal TestFlight was previously observed as Testing in the Personal Testing group; installation and qualification on another Mac remain unverified.

Two strict zoom runloop targets remain open. The recorded C9 workspace p95 is **34.639 ms** against **33 ms**, and preview p95 is **33.021 ms** against **33 ms**. They are earlier-candidate measurements preserved in the current repair ledger, not fresh C11 timing results. Do not round a miss down to a pass or weaken the threshold to claim completion.

Corrected-build physical drag delivery, final document/media selection and reading-position behavior, large-archive sustained qualification, minimum-supported-Mac resource behavior, controlled battery use, multiple displays and sleep/wake still need their applicable final checks. Earlier physical drag failures are relevant history; they do not prove that the latest implementation still fails.

Prioritize work as follows:

| Priority | Work | Evidence needed before calling it resolved |
| --- | --- | --- |
| First | Reproduce any crash, data-loss, unresponsive editor or unusable Search report on the exact build. | Minimal steps, actual build/source identity, result and recovery check. No current incident is invented here. |
| First | Complete corrected-build native drag and document-selection checks. | Real external receivers, physical input where automation is unreliable, exact transferred contents and preserved source. |
| Next | Close zoom responsiveness and large-media resource gaps. | Unchanged budgets, repeatable workload, thermal-valid timing and memory measurements, correct reading anchors. |
| Next | Qualify the lowest supported Mac and real display/sleep-wake conditions. | Declared hardware/OS, signed-product launch, sustained load, idle/active states and battery method. |
| Next | Resolve the requested Tasks weekly deadline experience. | User research on scheduling semantics; a bounded proposal preserving Today/Upcoming/Completed and capture-date integrity. |
| Ongoing | Simplify information architecture and terminology. | Observed task failures/confusion, small before/after usability studies and regression coverage. |

Apple submission is a distribution milestone. The internal production-acceptance flag remains false. Read the latest dated receipts when a status conflicts with an older report paragraph.

### Repeatable resource targets and qualification gaps

The selected minimum reference machine is an **M1 MacBook Air, 8 GiB, macOS 14**; it has not completed qualification. The observed development host is an **M5 Pro, 48 GiB, macOS 27.0.1**. Faster-host results are diagnostic evidence, not minimum-hardware acceptance. These are existing targets, not measurements newly established by this handoff. [E6]

| Measurement | Target and measurement boundary |
| --- | --- |
| Fixture launch | p95 ≤ 2 s to composition and native-layout readiness; not displayed pixels or shipped-bundle launch. |
| Actual product launch | 20 warm launches: p95 ≤ 2 s. Five separate reboot-cold launches: maximum ≤ 3 s. |
| Cold model search | p95 ≤ 100 ms from query mutation to the first model/group result, checking exact expected IDs; not keystroke-to-screen latency. |
| Cached model search | p95 ≤ 5 ms of per-read means from batches of 100; not individual-read tail latency. |
| Peak memory | RSS and sampled physical footprint each ≤ 512 MiB. Sampling may miss brief transients. |
| Settled memory | Median ≤ 256 MiB. |
| Retention growth | ≤ 32 MiB after 12 fixed-archive view recreation cycles. |
| Hidden idle CPU | ≤ 1% of one core with Auto Capture off. Enabled-product idle needs separate testing. |
| Battery | Three paired one-hour app-off/app-on windows; upper 95% incremental use ≤ 0.5 W and ≤ 2 percentage points/hour. Not yet measured under the controlled method. |
| Zoom | Input-to-layout p95 ≤ 50 ms; steady native runloop p95 ≤ 33 ms over 600 seconds. Both runloop gates remain open. |

Recorded input-to-layout values of 34.7454 ms for the workspace and 36.8500 ms for document zoom passed the 50 ms budget, while the separate runloop measurements failed. First native zoom into a 75 MP PNG reached a **496.3 MiB transient footprint**; this is an open concern requiring a media-specific target and reference-host measurement, not a proven fix or automatically a failure of the general 512 MiB budget.

Final 5k/10k archive and 600-second qualification remain pending. A previous large-archive run had a non-nominal thermal state and cannot establish numeric acceptance. Distinguish foreground readiness from background maintenance fully draining. The private-clipboard component idle phase does not cover the whole enabled Auto Capture coordinator and screenshot watcher. Keep raw samples, invalid runs and failures; a skipped check or favorable retry is not a pass.

## How Dot should learn and recommend improvements

For the first week, produce these concrete outputs:

1. **A version-stamped product map.** Walk the three core journeys and the feature checklist with fictional data. Record actual entry points and the user's mental model, including distinctions between dates, stored copies and scope.
2. **A friction backlog.** Each item needs starting state, reproducible steps, expected/actual behavior, user impact, evidence, workaround and an acceptance check. Avoid a list of cosmetic opinions.
3. **A research brief.** Prepare consented usability sessions for people juggling several projects. Observe time to first useful save, successful retrieval, capture-to-task conversion and recovery from a mistake. Do not add tracking to collect these measures.
4. **A current comparison study.** When researching comparable apps, use current official sources, dated prices/platform support and observed workflows. Compare capture effort, retrieval, task handoff, notes, privacy, resource use and portability. This handoff does not claim a researched competitor ranking.
5. **One bounded improvement proposal.** Choose a demonstrated problem and propose the smallest useful change, a prototype, test criteria and a rollback plan. State what remains unknown.

Potential hypotheses, not established findings: stable controls may improve trust more than more animation; preview continuity may reduce the work of reconstructing context; users may confuse receipt dates and planning dates; progressive disclosure may make 400-pixel-wide windows easier without hiding essential actions.

Use the existing resource budgets and exact run receipts. Report median/tail latency, peak/settled memory, idle CPU and state-specific energy with hardware and workload. A fast development Mac or a synthetic test cannot stand in for minimum-Mac battery qualification. Keep observed measurements separate from proposed targets.

### Proposal template

For each recommendation supply: the user problem; evidence and confidence; affected journey; current behavior; proposed behavior; capabilities preserved; accessibility and compact-window impact; data/privacy implications; performance budget; acceptance tests; risks; implementation boundaries; rollback; and the decision needed from Roey. Label estimates and hypotheses.

Do not treat this learning handoff as authorization to rewrite the app, reset Git, modify personal archives, add services, send messages, publish a new build or accept legal terms. Work within the task Roey assigns. Product recommendations can be concrete without making those changes first.

## Implementation map for R&D

The app uses SwiftUI and AppKit in one native application target. The named source files are responsibility boundaries, not separate independently deployed services. [S1–S10]

| Concern | Starting files under `native/Sources/DaBin` |
| --- | --- |
| Lifecycle and navigation | `ApplicationCoordinator.swift`, `AppDelegate.swift`, `AppState.swift`, `NavigationHistory.swift` |
| Shared chrome and primary routes | `BoardView.swift`, `DailyCaptureView.swift`, `RobotAppFrameView.swift`, `WorkspaceInput.swift` |
| Capture and durable storage | `InputService.swift`, `CaptureStore.swift`, `CaptureRepository.swift`, `OriginalFileStorage.swift`, `DailyArchive.swift` |
| Clipboard and auto capture | `AppClipboard.swift`, `CaptureClipboard.swift`, `AutoCaptureService.swift`, `ScreenshotFolderMonitor.swift`, `ClipboardRetentionService.swift` |
| Captions and date identity | `DailyScreen.swift`, `WeeklyScreen.swift`, `WeeklyCaptureSnapshot.swift`, `CaptionSelection.swift` |
| Tasks and attachments | `TodayPlanningScreen.swift`, `TaskPlanning.swift`, `TaskDetailContent.swift`, `TaskAttachmentPreview.swift`, `TaskPageSections.swift` |
| Projects and notebooks | `ProjectWorkspaceView.swift`, `ProjectManagement.swift`, `ManagementTransaction.swift`, `WorkspaceStore.swift`, `RichNoteEditor.swift`, `RichNoteDocument.swift` |
| Search and indexing | `SearchTextIndex.swift`, `SearchTextCache.swift`, `ContentIndexService.swift`, `LocalDOCXTextExtractor.swift`, `SearchScreen.swift` |
| Media and magnification | `CaptureImageResolution.swift`, `CaptureImageRegion.swift`, `CaptureTextReader.swift`, `CaptureZoom.swift`, `WorkspaceZoomLayout.swift` |
| Robot and displays | `CornerController.swift`, `RobotPlacementPolicy.swift`, `RobotLifecycle.swift`, `RobotProjectSignView.swift`, `TaskTimerRobotPresenter.swift` |
| Transfer, removal and recovery | `NativeContentDrag.swift`, `CaptureRemoval.swift`, `ArchiveBackup.swift`, `ProjectWorkspaceExport.swift`, `ShelfExport.swift` |

For a bug, follow one real user action through its state owner, persistence boundary and UI update. Prefer the existing debugging guide and focused production-path tests over a large refactor. Before building or running tests, inspect the current runner and documented isolated-data options. Do not improvise commands that point fixtures at the user's archive.

Core invariants: Core Data owns the capture index; readable file archives and previews are derived projections. Delayed previews/indexing/reminders must not resurrect deleted records or overwrite authored content. Retain failed writes and recovery journals. Search optimization must preserve exact Unicode-aware results. Large coordinators still exist, so “modular” describes responsibilities rather than uniformly small files. For main-thread archive-maintenance research, start with `ARCHITECTURE.md` and `DEBUGGING.md` in the frozen native directory: moving projection work off the main actor requires immutable inputs, revision checks, serialized writes and explicit backup/shutdown flushing—not detached access to mutable models.

## Evidence directory

On the current Mac, the workspace is `/Users/roeylibfeld/Documents/ChatGPT/DaBin`. Paths below are relative to that workspace. The portable handoff contains the product explanation, not personal archives, credentials or the entire source tree.

| ID | Source and scope |
| --- | --- |
| E1 | `LOCAL_APP_SOURCE.txt` and installed `~/Applications/DaBin.app/Contents/Info.plist`: installed version and source pointer. |
| E2 | `repair-157-2026-11-03/repair157-acceptance-ledger.json`: candidate-specific qualification, failures, follow-ups and later addenda. |
| E3 | `app-store-review-submission-157-2026-11-04/submission-status.json`, `apple-waiting-for-review.txt`: submitted build, dated Apple status and manual-release setting. |
| E4 | `repair-157-2026-11-03/candidate11-local-running-verification.json`: preserved local-delivery evidence. |
| E5 | `repair-157-2026-11-03/candidate11-source/native/Resources/PrivacyPolicy.md`: bundled app policy. |
| E6 | `git-restore-2026-10-12/source/docs/qa/full-local-qa-2026-10-15/harness/performance-harness/Config/ReleasePerformanceBudgets.json` and the current repair report: budgets, measurement scopes and pending hardware qualification. |
| S1 | Frozen `Sources/DaBin/BoardView.swift`, `ApplicationMenu.swift`, `SettingsScreen.swift`, `Domain.swift`: vocabulary, entry points and settings. |
| S2 | Frozen `AutoCaptureService.swift`, `AutoCaptureSettings.swift`, `ScreenshotFolderMonitor.swift`, `AppClipboard.swift`: intake and own-copy behavior. |
| S3 | Frozen `TodayPlanningScreen.swift`, `TaskPlanning.swift`, `TaskPageSections.swift`, `TaskDetailContent.swift`: current task behavior and visible scopes. |
| S4 | Frozen `ProjectWorkspaceView.swift`, `ProjectManagementView.swift`, `ProjectManagement.swift`, `WorkspaceStore.swift`: project organization. |
| S5 | Frozen `RichNoteDocument.swift`, `RichNoteEditor.swift`, `ScratchpadView.swift`, `NoteDrawingView.swift`: notebooks and limits. |
| S6 | Frozen `ArchiveBackup.swift`, `CaptureRemoval.swift`, `WorkspaceStore.swift`, `SearchTextCache.swift`: preservation and recovery. |
| S7 | Frozen `WeeklyCaptureSnapshot.swift`, `WeeklyScreen.swift`, `SearchTextIndex.swift`, `ContentIndexService.swift`: dates and retrieval. |
| S8 | Frozen `RobotPlacementPolicy.swift`, `RobotProjectSignView.swift`, `TaskFocusSession.swift`, `ReminderService.swift`: robot, timer and reminder distinctions. |
| S9 | Frozen `ProjectWorkspaceExport.swift`, `ShelfExport.swift`, `ExplorerTransfer.swift`, `NativeContentDrag.swift`: reuse and transfer. |
| S10 | Frozen `ClipboardRetentionService.swift`, `ClipboardRetentionSettings.swift`, `QuickAccess.swift`: cleanup and access. |

Public support: [DaBin Support](https://dabin-support.asterixrl.chatgpt.site)

Public privacy policy: [DaBin Privacy Policy](https://dabin-support.asterixrl.chatgpt.site/privacy.html)

The accompanying `FEATURE_AND_FLOW_CHECKLIST.md` is an observation checklist, not completed QA. `START_HERE_FOR_DOT.txt` is a ready-to-paste assignment. `VERSION_AND_EVIDENCE.json` records the handoff's baseline and evidence hashes. `PERFORMANCE_TARGETS.json` preserves the exact existing budget configuration and its measurement definitions.
