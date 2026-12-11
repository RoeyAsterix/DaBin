# Changelog

## 0.4.108 (282) — Compact cards and local meeting assistance, 2026-12-11

Compact icon actions wrap consistently across project files, captions, task cards and search results. Typography, long titles and metadata align across themes and larger reading sizes. The compact robot recorder keeps comments visible and places recording/context options behind a gear. Meeting context uses only same-project saved sources; transcription and AI run locally with explicit Apple Intelligence consent and no cloud fallback. Guides and both websites now document these controls. Local/private testing only; no new Apple or stable binary release is asserted.

## 0.4.108 (227) — Project-wide Orbit lines, 2026-12-01

Projects now connect the project header and ordinary cards with a continuous curved rail and small endpoint dots. The old isolated ribbon strips are removed. Connections stay outside the cards, preserve their controls and keep AI producing-prompt links distinct from project membership.

## 0.4.108 (226) — Connected files and unified task actions, 2026-12-01

AI file threads use continuous, filled connections between a saved producing prompt and its exact files, both inline in Projects and in the full reader. Dedicated gutters keep connections clear of text and controls; unrelated or missing prompts are not joined.

Task actions now share one button family across cards, details, comments, planning, focus, reminders, attachments, approval and handoff. The completion switch, selection controls, keyboard shortcuts and existing file/version behavior are preserved.

## 0.4.108 (225) — A clear menu bar, 2026-11-30

The camera-island robot stays centered below the camera housing and the macOS menu bar. Recording signs, voice recorders, reminder clocks and capture reactions use the same protected space, keeping menu-bar shortcuts available.

This build also includes explicit service startup and shutdown ownership, synchronized search caches, audio queue ownership and automated architecture checks. Closing a menu releases keyboard input immediately while its visual transition finishes, so one Escape returns from project management.

## 0.4.108 (224) — More room for Captions

File artwork leads the card. The filename, project, time and file type share a row when they fit, and the file actions stay visible underneath. The Captions inbox shows two cards across in wider windows and returns to one column at higher zoom.

## 0.4.108 (223) — Caption card controls

Copy, Make task, Original folder and Trash are available directly on expanded caption cards. Captions with a reminder or parent task also show the relevant shortcut. The Projects lobby has a direct Original folder button on ordinary saved media.

## 0.4.108 (222) — File previews

Cards can recover artwork from saved Illustrator files and embedded document covers when a generated thumbnail is missing. Pasting an image with a text or link alternative keeps the image on the card.

## 0.4.108 (221) — Menu dismissal

Clicking outside a toolbar menu dismisses it. Clicking the source card closes its actions before the card can open. DaBin also dismisses its floating menus on a click in another app.

## 0.4.108 (220) — Clearer caption and task cards, 2026-11-30

Captions lobby images and document pages use larger, stable previews with the filename and receipt details beneath. Collapsed Orbit projects show their filtered card and task counts. Expanded task cards use larger, wrapping Open task, Plan & steps and Reminder buttons.

## 0.4.108 (219) — File-anchored Orbit threads, 2026-11-30

Saved AI deliverables open and close their prompt thread directly from the file card in Projects. The producing prompt, related files and earlier saved turns stay connected to their original captures. File previews, saved-copy actions and native dragging reuse the existing verified file handling.

## 0.4.108 (218) — Stability and scrolling, 2026-11-29

Unavailable file references no longer start repeated preview jobs when their saved original is missing. Restoring the original makes the preview eligible again. Zoom holds its layout guard through a window resize, and large search, project and capture columns use small, stable groups of cards to limit layout work while preserving navigation and scroll position.

Projects lobby cards lead with larger previews of saved images, PDFs and other supported content. Authored titles stay beside the upper-left selection control, with prompts and filing details below the preview. Unsupported files keep their filenames. Image and PDF cards offer a separate full-screen reader, while AI files retain their verified saved-copy and approval controls.

## 0.4.108 (217) — Large-document search, 2026-11-29

Search prepares native text offsets once when indexing long document excerpts. Matching, original wording, saved-file handling and the cache limit keep their existing behavior. Expanded QA covers the Orbit menus and verifies that asynchronous UI fixtures finish cleanup before passing.

## 0.4.108 (216) — Orbit workspace, 2026-11-29

Orbit puts the project picker and global search together above Projects, Tasks and Captions. The Projects board connects saved prompts to their exact outputs and linked tasks. A wide workspace previews a card beside the board. Tasks fold by project, and Captions keeps file-type filters visible in Day and Week. Classic remains available in Appearance.

## 0.4.108 (195) — Opening DaBin and switching tabs, 2026-11-16

Opening DaBin from Finder or the menu brings Daily forward immediately. Clicking the island robot follows the same motion path in a shorter time. Captions reuses its set of processed cards. Tasks prepares the selected view and sizes the compact window from the visible cards in that project. [Opening and tab measurements](docs/qa/open-tabs-195/REPORT.md)

## 0.4.108 (194) — Local responsiveness fixes, 2026-11-16

Day and Week reuse their grouped cards while the selection stays the same. The Daily window measures only the displayed project and stops sizing rows when it reaches its height limit. Opening an archive no longer loads every capture twice on a clean launch. Search displays matching cards before preparing excerpts for the rest of the results. [Measurements and regressions](docs/qa/speed-check-194/REPORT.md)

## 0.4.108 (193) — Task calendars, 2026-11-16

Tasks now show one DaBin calendar for each date. Deadlines and reminders retain their time controls. The same calendar handles focus scheduling and search date ranges. [Calendar and Store checks](docs/qa/task-calendar-193/REPORT.md)

## 0.4.108 (192) — Local release candidate, 2026-11-16

Restoring a backup preserves existing project notes, including their original text encoding. Backups made before a project rename can restore a matching deleted note under its current project. Moving an archived note respects the destination note’s visibility. A new project can reuse a deleted project’s name without inheriting a hidden note. [Production review](docs/qa/production-review-192/REPORT.md)

## 0.4.108 (191) — Menus during window resizing, 2026-11-16

Bubble menus use the available window height and keep the active submenu open as the window grows or shrinks. The project picker keeps its search field and management commands reachable. An open menu stays beside its card or toolbar control when resizing the window.

## 0.4.108 (190) — Card actions and notebook recovery, 2026-11-16

Deleting a selection now preserves drafts on other cards and in the task composer. When deleting an individual card with unfinished edits, DaBin explains which edits will be discarded. In compact Bubble windows, card menus scroll into view above the footer so the last command can be clicked.

When a reMarkable notebook is restored from Recently Deleted after reconnecting a backup, **Sync now** checks for changes in the source PDF.

## 0.4.108 (189) — Guided walkthrough and gallery, 2026-11-16

The robot demonstrates the colored project picker, the red eye for active Auto Capture, the red ear for a voice memo, and the gear beside Search. The example follows Classic and Bubble controls, including each theme’s command for turning a capture into a task.

The [illustrated guide](docs/guide/index.html), [one-minute narrated walkthrough](docs/app-store/distribution-0.4.108-189/Guide/DaBin-walkthrough.mp4), and [Mac screenshot gallery](docs/app-store/distribution-0.4.108-189/Screenshots/) show the updated workspace. Classic Projects now keeps notebook previews stable when a macOS scrollbar appears at the edge of the list.

## 0.4.108 (188) — Responsive menus and recording controls, 2026-11-16

The record button turns red during capture. Settings sits beside Search, leaving more room for the project name. The whole project button opens the picker and uses the selected project's color. In Bubble, the search field, tabs, and menus adapt when you expand or restore the window.

## 0.4.108 (187) — Bubble workspace, 2026-11-15

Bubble uses pearl and plum backgrounds with a matching robot frame and a project-colored edge on each card. The active tab stays in place, and submenus group their choices in a short, scrollable panel. On wide windows, Day arranges text, files, and tasks together in chronological rows. In Day and Week, select a card to reveal the bulk actions.

## 0.4.108 (186) — Auto Capture island feedback, 2026-11-15

The recording robot reacts to a saved caption on its current display, even if the pointer stays over the island. After a drop or paste, the robot finishes its feedback and can react to the next automatic save.

## 0.4.108 (185) — Robot reactions, 2026-11-15

- Drop a caption onto the island or corner robot to see it toss or shuffle a chat bubble. Files get a hug or a balancing trick. When the robot is already holding its project sign, it gives the sign two taps for a caption or dips and lifts it for a file.
- Auto Capture adds three gestures to the save confirmation: the robot tips its sign from hand to hand, drums its rim, or peeks over the top. Quick saves share a receipt, and Reduce Motion keeps the confirmation still.

## 0.4.108 (184) — Preview zoom, 2026-11-15

Pinch or use the zoom controls to inspect an image, screenshot or PDF. Text captions, links, videos and other files stay at their reading size in both the workspace and Extended View. Scroll through a document or double-click a word in a caption to select it.

## 0.4.108 (183) — Bubble workspace, 2026-11-15

- The robot's window follows the shape of a Bubble card, with a pearl edge and matching hands and feet. Increase Contrast and Reduce Transparency give the frame a solid outline.
- Long action and filing menus scroll inside the open menu. The Back control stays visible, and moving between submenu levels follows the direction of travel. Reduce Motion switches levels immediately.
- The Bubble weekly timeline shows every date in the selected range, including empty days. Wide windows show columns. In a narrow window, choose a date in the strip to read its cards, or click the day heading to open Daily.

## 0.4.108 (180) — 2026-11-13

Pin cards to a project shelf with one click. Open a caption to see its preview and comments together, or jump to Reminder and Details. Set an optional keyboard shortcut in Manage projects to file a selected card or save copied files straight to that project. Find reMarkable notebook import at the bottom of Storage.

## 0.4.108 (179) — 2026-11-13

- DaBin’s walkthrough pairs facial expressions and hand gestures with each example. The footer’s **Start walkthrough** link is bold purple. Replay or use spoken explanations in any chapter. Reduce Motion supports stepping through the examples at your pace.
- The new **Bring the sketchbook off the tablet** chapter demonstrates one-way reMarkable import from a local companion library or PDF export folder. Its fictional notebook appears as a separate PDF in the chosen project. [Release materials](docs/app-store/distribution-0.4.108-179/).

## 0.4.108 (178) — 2026-11-13, guided walkthrough

- A Blender-animated DaBin demonstrates fourteen chapters inside the workspace, moving from the control in use to the result. The robot carries the example file, brings out the reminder clock and lifts its reel recorder during the voice chapter.
- A single fictional project connects capture, exporting by drag, task reminders, English voice transcription, file organization, search, filters, daily and weekly history, and Appearance and Buddy settings. Each chapter supports replay, optional spoken narration and a still, manually stepped example with Reduce Motion.

## 0.4.108 (177) — 2026-11-13, camera island reactions

- DaBin follows the pointer around the camera housing and holds still for a click.
- A due reminder keeps DaBin at island size while he tosses and catches an alarm clock. The task title sits on a small brass-mounted sign. Press the clock or DaBin to acknowledge and open the reminder.
- Reduce Motion uses a steady reminder pose. [Native QA results](docs/qa/island-companion-177/verification.json).

## 0.4.108 (176) — 2026-11-13, island robot and recording controls

- Opening DaBin starts from the robot’s visible pose beside the camera, including a partial peek or retreat. The small robot unfolds into the workspace and follows the same route back to its perch.
- The header shows an eye for Auto Capture or an ear for a voice session. A filled tile and pulsing outer ring mark active recording. A badge marks pause, and Reduce Motion keeps the symbol and ring still.
- Installed locally after 12 targeted suites passed 47,336 checks and the native Search gate passed another 1,585. [Build and verification record](docs/qa/record-and-robot-2026-11-13/verification-index.json).

## 0.4.108 (175) — 2026-11-13

- Drag the robot head or use the six-dot grip to the right of Search to move the workspace between displays. An expanded window restores under the pointer as the drag begins.
- Added a [one-page reMarkable guide](docs/DaBin-reMarkable-Quick-Guide.pdf) covering connection, notebook updates, tasks and PDF fallback.

## 0.4.108 (174) — 2026-11-12, one-way reMarkable notebooks

- Adds an optional local reMarkable folder connection under Settings → Storage, with a project destination, sync status, manual refresh and Disconnect.
- Imports supported handwritten notebooks and PDF/image exports as previewable PDF captures. Changed notebooks update the same card while preserving tasks, comments, project choices, custom titles and the original capture date.
- Watches folder changes without a repeating scan timer. Source notebooks stay read-only; unsupported pages request a PDF export, and paper templates currently appear on plain paper with a warning.
- Journals PDF replacements for interrupted-save recovery. Disconnect and source deletion keep saved copies; local deletion suppresses reimport. Backups retain imported copies; reconnect explicitly after a restore.
- Installed and signature/byte-verified locally. The approved companion connection imported 51 notebooks, restored after app replacement, and repeated sync kept 51 without duplicates. A real 48-page notebook opened and navigated in DaBin and opened in Preview.
- Seventeen selected suites pass 1,813 native checks, with 1,585 mandatory Search input checks and 33 Python QA checks. [Validation and actual limits](docs/qa/remarkable-2026-11-12/REPORT.txt). App Store review remains pending at the owner's request; build 174 has not been uploaded.

## 0.4.107 (173) — 2026-11-12, project viewport restoration

- Restores the selected project card after the native list applies its real row heights, and avoids recording an estimated intermediate position as navigation history.
- Preserves the reading anchor when new captures arrive while keeping manual scrolling and real window resizing in control of the viewport.
- Final regressions passed and build 173 is installed locally, with matching signatures and app/helper bytes. The latest verified internal TestFlight build is 172. [Installation receipt](docs/qa/full-qa-172-2026-11-12/installed-173.json). [Full QA campaign](docs/qa/full-qa-172-2026-11-12/REPORT.md).

## 0.4.107 (172) — 2026-11-12, task comments and workspace controls

- Uses themed calendar controls throughout Captions, Projects, Search, task planning and reminders. Changing a deadline’s day preserves its local time.
- Places the focus duration between Copy and More. The same timer editor survives narrow/wide layout changes with unsaved values intact.
- Opens Add comment with the caret ready for typing. Return creates a line and Command-Return or Post saves a reply below the task description.
- Previews an extended Projects card on the right with one click and opens the card with a double-click. Compact windows keep their existing opening action.
- Adds width and height under Appearance, Use current size as default and Reset, with fitting to the active display.
- Installed locally and available in the Personal Testing internal TestFlight group, with the exact uploaded package validated. [Feature verification](docs/qa/workspace-172-2026-11-12/REPORT.md) · [Delivery evidence](docs/qa/testflight-172-2026-11-12/release-status.json).

## Changes included in 0.4.107 through build 171 · Projects

- Drag a project above or below another in Manage Projects. The project picker follows the saved order. Searching or switching between Active and Archived preserves the positions of hidden projects.
- Open the current project’s Finder folder directly from the Projects toolbar. All projects opens the archive root and Unfiled opens its own folder.
- Projects displays bulk actions when cards are selected. The always-visible count and Select all row, pin filter, Paste button and Add files button have been removed. File drops, keyboard paste and individual card selection remain available.

## 0.4.106 (162) — 2026-11-10, task completion switch

- Uses one completion switch across Today, task-status controls, project cards and Explorer: grey/X on the left for open tasks, green/check on the right for completed tasks.
- Adds a 0.24-second smooth artwork transition within a stable 50×32-point target. Existing saved actions, keyboard behavior and accessibility IDs remain intact; list layout animation stays separately controlled. Reduce Motion is respected in source but the enabled system-preference path was not exercised.
- Final-source project/Today checks pass 2,210 assertions and fresh native Search passes 1,585. The earlier six-suite run passes 6,574 before a border-only correction; visual evidence matches the exact promoted artwork. [QA report](docs/qa/task-completion-switch-2026-11-10/REPORT.md) · [Release notes](docs/RELEASE_NOTES_0.4.106.md).
- Installed locally with verified ad-hoc signatures, matching app/helper/updater hashes and successful reopening. The previous app is backed up; the installer did not change archive files. App Store candidate 161 remains unchanged. No Apple upload, submission or broader release-readiness claim.

## 0.4.105 (161) — 2026-11-09, local voice and task-attachment candidate

- Follow-up validation on 10 November bounds the complete voice stop/save/quit wait, preserves ongoing recovery after timeout, and removes polling for save completion. Project filtering now publishes consistent selection/anchor changes together and skips unchanged updates. [Current fixes and validation](docs/qa/remaining-issues-2026-11-10/REPORT.md) records passing desktop-independent tests and the remaining timing, live-input and signing gates.
- Reuses bounded immutable receipt date/clock labels, preserving locale and saved-offset behavior while avoiding repeated formatter construction. The earlier source passes 96 nonfocus suites and 185 tooling checks; all 64 window fixtures compile. These retain their original source scope. Current-source Header/Search/playback/robot checks, 185 tooling tests and unsigned archive04 pass separately; canonical zoom and VoiceUI hover, actual task drops and live/signing qualifications remain open.
- Adds local Mac audio/microphone voice captions, optional offline English transcription and anonymous speaker labels, plus-menu recording controls and the robot's tape recorder. See the [voice qualification report](docs/qa/voice-captions-2026-11-09/REPORT.md) for platform requirements and remaining live/hardware checks.
- Accepts files, images and saved captions as attachments by dropping onto a task card or its open content area. Shared destination feedback covers Tasks, Captions, Projects and search; native receipt preserves file grants/promises and internal caption identity.
- Keeps repeated internal drops idempotent, Copy/Paste independent, original files intact and delayed imports guarded against deleted destinations. The [task attachment report](docs/qa/task-attachments-2026-11-09/REPORT.md) records 11 selected passing native suites and 101 Python tests.
- Makes Plus-menu and voice-detail accessibility controls individually reachable, and stops recorder reel animation when its native window hides. The current source-bound checks and retained fixture corrections are recorded separately in the QA report.
- Subsequently installed locally as 0.4.105 (161), with the required 1,585-check native Search gate, ad-hoc signatures and matching installed app/helper/updater hashes. [Local delivery evidence](docs/qa/local-audio-option-20261110T193500Z/REPORT.md). Archive04 passes 57 unsigned packaging checks; live hardware/input and signed-distribution gates remain open, with no Apple upload or submission implied.

## 0.4.104 (160) — 2026-11-08, full-flow QA and reading-position stability

- Preserves Explorer's current capture and reading position when a native scrollbar gutter changes width during an incoming capture. Real window/pane resize and user scrolling still release insertion protection.
- Explicitly isolates pending window-layout requests to the main actor, matching AppKit's threading contract.
- Adds narrow-window native comment-posting and transient scrollbar-gutter regressions; corrects the generated test inventory and local version metadata.
- The [full-flow QA report](docs/qa/full-flow-2026-11-08/REPORT.md) owns baseline results, final verification, delivery and remaining performance/hardware qualifications. This entry does not claim Apple submission or an all-green release gate.

## 0.4.103 (159) — 2026-11-08, project preview full screen

- Activates DaBin when the image/PDF preview arrows open or re-present their full-screen reader from a nonactivating project/task panel.
- Uses the preview's actual host window for display placement and return focus. An existing reader follows the workspace if it moved to another display while hidden.
- Adds actual Projects card → preview arrows → reader regression coverage, including loaded content, inactive-app activation, unrelated key windows, Close/Escape/Command-W, reopening and draft preservation.
- Qualification and local delivery are tracked in the [preview full-screen report](docs/qa/project-preview-fullscreen-2026-11-08/REPORT.md).

## 0.4.102 (158) — 2026-11-08, task comments and robot activation

- Shows saved task comments immediately below the task content as a readable thread, with an Add comment action beneath it.
- Opens the editor only when requested or when recovering a pending reply/edit. Closing the editor preserves its draft; posting returns to the saved thread.
- Retains per-comment editing, confirmed deletion, Undo, native text selection and recovery. Ordinary capture inspectors keep their existing presentation.
- Accepts quick retry clicks on the companion, rejects queued clicks after it hides, and keeps the camera-island robot above the menu bar while corner/workspace windows retain their normal level.
- Makes held project and saved-item signs clickable, including the rendered plate during motion, while retaining camera and stage-margin exclusions.
- Qualification and local delivery are tracked in the [task-comments report](docs/qa/task-comments-2026-11-08/REPORT.md).
- Robot activation qualification and combined local delivery are tracked in the [island-click report](docs/qa/island-click-2026-11-08/REPORT.md).

## 0.4.101 (157) — 2026-11-03, repair candidate

- Corrects native drag handoff and card-row Select All routing; retains independent controls and native text selection.
- Uses actual document magnification, prepares PDF fitting after viewport layout, reuses bounded image regions and preserves native 100% pixels.
- Reduces repeated long-text/archival work and redundant zoom/anchor layout; keeps Notes Undo/Redo accessible.
- Source preparation only. Exact qualification, retained failures, local installation and distribution status belong to the [repair report](docs/qa/repair-157-2026-11-03/REPORT.txt). Timing, physical transfer, final media, hardware and signed-product gates are not waived. [Release notes](docs/RELEASE_NOTES_0.4.101.md).

## 0.4.100 (156) — 2026-11-03, task and reminder drag access

- Restores a separate saved-content drag label in task and reminder-only detail pages, transferring complete text or the saved original file through the existing native drag path.
- Keeps title editing, text selection, completion, comments and reminder controls independent; reminder-only captures preserve their original type and reminder.
- Adds regressions for complete task/follow-up payloads, original-file preservation and independent controls. Corrects test expectations for DaBin clipboard-origin metadata and synthetic external clipboard arrivals without changing production suppression or timing budgets.
- Completed the full QA campaign and installed local ARM64 Release build 156 with verified ad-hoc signatures and app/updater hashes. Direct QA passed 146/149 suites; selected Store/sandbox/XCTest checks passed. Intermittent native drag, timing, document-visibility, warning and hardware gates remain open in the [QA report](docs/qa/full-qa-155-2026-11-03/REPORT.txt). Last documented TestFlight remains 153; no Apple upload or public submission. [Release notes](docs/RELEASE_NOTES_0.4.100.md).

## 0.4.99 (155) — 2026-11-03, task selection-row cleanup

- Removes the idle item-count and Select all row from Tasks, including the empty-view count.
- Retains every card's selection button and shows bulk actions after selection. Other destinations keep their existing selection controls. Local validation and delivery are tracked in the [task selection-row report](docs/qa/task-selection-row-2026-11-03/REPORT.txt). [Release notes](docs/RELEASE_NOTES_0.4.99.md).

## 0.4.98 (154) — 2026-11-03, task section cleanup

- Removes the separate Unplanned tasks section and keeps undated tasks in the main Today list without changing their dates or project assignments.
- Preserves selection, task actions and manual ordering of scheduled tasks. Local validation and delivery are tracked in the [task-section report](docs/qa/tasks-section-2026-11-03/REPORT.txt). [Release notes](docs/RELEASE_NOTES_0.4.98.md).

## 0.4.97 (153) — 2026-11-03, caption original shortcut

- Adds **Show original** beside Copy in caption details for saved files and links, using the Mac's default application. Plain notes omit the unavailable action.
- Keeps Copy and Show original together in narrow layouts, with Make task and the existing More menu actions retained.
- Installed locally after five Direct Release suites pass 3,464 assertions, including the fresh native Search gate, and review of three native renders. Clean compilation, strict signatures, installed bytes and live caption presentation pass. The [caption-action report](docs/qa/caption-show-original-2026-11-03/REPORT.txt) retains the unverified physical second-display Search scenario. [Release notes](docs/RELEASE_NOTES_0.4.97.md). No distribution update is implied.

## 0.4.96 (152) — 2026-11-03, clipboard recording local update

- Prevents automatic captions from DaBin's own Copy/Cut actions, including native selections in nonactivating windows and explicit single/multi-item copies. Original clipboard formats and intentional manual Paste remain available.
- Consumes DaBin's clipboard change at keyboard handoff while preserving excluded external applications across a rapid copy and app switch. Origin checks inspect metadata before loading content; no new polling timer or permission is added.
- Installed locally after seven final-source Direct Release suites pass 1,991 assertions, including native Search. Final compilation has no compiler warnings or errors; strict signatures, installed bytes and startup readiness pass. Installed recording stayed paused; behavioral regression uses private pasteboards. The [clipboard report](docs/qa/auto-capture-own-copy-2026-11-03/REPORT.txt) retains earlier attempts and the unverified physical second-display Search scenario. [Release notes](docs/RELEASE_NOTES_0.4.96.md). No Apple distribution update is implied.

## 0.4.95 (151) — 2026-11-03, saved-task redesign local update

- Replaces the saved-task tab dropdown and embedded zoom canvas with one scrolling page, a wrapping native title and fitted content. Comments, Reminder and Plan & steps expand below the content without losing drafts or comment Undo.
- Keeps generated image filenames as original-file metadata. Image/PDF previews offer a lower-right full-screen action with Close, Escape, page navigation and Open original; task cards retain previews and selection.
- Uses the simpler reading page for captures opened from Tasks while preserving reminder-only follow-ups and original content types. Removes a redundant selectable-filename accessibility label from the separate Captions view after the initial installed candidate exposed a native accessibility recursion crash.
- Eleven targeted Direct Release suites pass 7,462 assertions; thirteen current-source fictional-data visuals are reviewed. The corrected Release build, fresh native Search gate, strict ad-hoc signatures and installation match their receipts. Read-only installed smoke confirms image opening, full-screen/Escape return and stable external accessibility traversal with the saved reminder unchanged. Failed attempts and the earlier installed candidate's crash are retained in the [task-redesign report](docs/qa/task-redesign-2026-11-03/REPORT.txt). [Release notes](docs/RELEASE_NOTES_0.4.95.md). No full requalification or distribution update is implied.

## 0.4.94 (150) — 2026-11-02, embedded project-management local update

- Opens Manage projects inside DaBin below the shared header, with responsive scrolling and the original view and drafts kept mounted.
- Done, Back and Escape return to the original view; Back and Escape cancel an open management form first. Rename, archive, restore, move, remove and delete remain available.
- Seven targeted suites passed 7,913 checks, compact/wide visual review passed, and the local build/install was verified. Live checks confirmed the embedded manager, native Search focus and Done returning to Captions without project changes. Evidence: [project-management report](docs/qa/project-management-inline-2026-11-02/REPORT.txt), [release notes](docs/RELEASE_NOTES_0.4.94.md). No full requalification or distribution update is implied.

## 0.4.93 (149) — 2026-11-02, Captions cleanup local update

- Removes the inline “An Idea/Task for…” box from Captions so saved content starts directly below the view controls. Paste, drop and the header's New task action remain available.
- Updates empty-state and walkthrough guidance for the simpler layout; existing task/note editors and stored drafts remain.
- Installed locally after targeted QA, native Search, visual review and strict signature checks; live Captions confirms the box is absent and its retained controls remain available. Evidence: [Captions cleanup report](docs/qa/captions-cleanup-2026-11-02/REPORT.txt), [release notes](docs/RELEASE_NOTES_0.4.93.md). Earlier results retain their original scope; no full requalification or distribution update is implied.

## 0.4.92 (148) — 2026-11-02, saved-task detail local update

- Keeps saved-task text or media at the top, with Comments, Reminder and section navigation directly below. The task inspector follows beneath at compact and expanded widths.
- Preserves content reading, previews, drafts and existing actions while retaining the responsive layout for non-task captures.
- Built and installed locally with source-bound tests, six reviewed native visuals, strict signature verification and installed-app checks recorded in the [task-detail report](docs/qa/task-detail-2026-11-02/REPORT.txt). [Release notes](docs/RELEASE_NOTES_0.4.92.md). Prior QA and App Store materials retain their original scope; no upload or public submission is implied.

## 0.4.91 (147) — 2026-11-02, Week and shared-header candidate

- Shows each weekly caption once on its original capture date, without repeating task carryover across later dates; the selected project filters Captions and Tasks.
- Keeps logo, Record, project, New task, Settings, download/export management, expand and close in one shared header. Long project names truncate to fit.
- Keeps global search above Projects, Tasks and Captions tabs, with the selected tab's options below. Preserves card selection, bulk actions, unfinished drafts and existing robot interactions.
- Source-bound test results, local delivery and distribution status belong to the [central report](docs/qa/weekly-header-2026-11-02/REPORT.txt). [Release notes](docs/RELEASE_NOTES_0.4.91.md). Build 146 remains the last verified internal beta; prior results and open performance/release gates retain their original scope.

## 0.4.90 (146) — 2026-11-02, robot-head return action

- Double-click the visible robot head to collapse the open workspace through its existing return animation to the configured companion location, whether the camera island or selected corner.
- Preserves the current view, unfinished edits, recording state, ordinary dragging and the other expand/restore controls.
- Source-bound testing and local delivery are pending in the [central report](docs/qa/head-double-click-2026-11-02/REPORT.txt). [Release notes](docs/RELEASE_NOTES_0.4.90.md). Previous QA evidence and unresolved release gates retain their original scope.

## 0.4.89 (145) — 2026-11-01, recording-sign candidate

- Keeps the regular robot holding the project-name sign during active named-project recording.
- Defers task-alarm presentation while recording owns the robot, preserving unacknowledged reminders, due tasks and focus-completion receipts.
- Releases recording ownership when recording ends and the existing pause, workspace and interaction conditions permit presentation.
- Source-bound testing and local delivery are pending in the [central report](docs/qa/recording-sign-2026-11-01/REPORT.txt). [Release notes](docs/RELEASE_NOTES_0.4.89.md). Earlier optimization results and unresolved gates retain their original build 144 scope.

## 0.4.88 (144) — 2026-11-01, final qualification candidate

- Restores native keyboard focus in the Search project filter on macOS 27, preserving project scopes and adding direct menu-action and compact-layout coverage.
- Uses scoped contiguous UTF-8 comparisons for preview text while retaining exact source bytes, native reader ownership, selection and the original noncontiguous-storage fallback.
- Reuses a current-capture lookup for startup preview/index preparation and deferred archive repair, reducing repeated full-list scans.
- Invalidates cached membership after capture-array changes and retains exact-object admission for asynchronous preview/index results.
- Skips unnecessary ready text/task preview and ineligible/already-indexed admission work while preserving file-validation, cancellation, recovery and queue bounds.
- Retains zoom settings, permanent search, card selection and bulk actions, task/project/note workflows and robot placement options.
- Measurements, final tests and local delivery remain pending in the [central report](docs/qa/optimization-2026-11-01/REPORT.txt). [Release notes](docs/RELEASE_NOTES_0.4.88.md).

## 0.4.84 (140) — 2026-10-17, final qualification candidate

- Expanded-reader changes preserve full text, native selection, zoom and reading anchors.
- Selector input keeps native focus and makes Space/range actions use the actual event context.
- Project viewport restoration re-arms bounded history after type/date navigation without discarding the final zoom anchor.
- Long-text search acceleration keeps exact results/snippets and a bounded previous-line cache; oversized lines remain complete.
- Final source qualification, tests and actual delivery status are recorded in the [central report](docs/qa/production-ready-2026-10-17/REPORT.txt). [Release notes](docs/RELEASE_NOTES_0.4.84.md). No production, upload or Apple approval is inferred from source changes.

## 0.4.83 (139) — 2026-10-17, source candidate under QA

- Preserves note Undo/Redo across exact autosave echoes and clears stale native undo ranges after actual document replacement/deletion.
- Shares bounded rich-note Copy/native drag/copy-command handling, retaining editable rich data and the plain-text fallback.
- Aligns expanded task reading with normal attachment policy while retaining parent task drafts and context.
- Extracts a shared bounded metadata reader and plans backup restore from one validated workspace snapshot with exact bytes; caller limits and changed-file refusal remain enforced.
- Handles invalid metadata string-field types without a validator exception, preserving strict field and submission gates. Adds a module/debugging guide and source-bound QA records.
- [Release notes](docs/RELEASE_NOTES_0.4.83.md) · [QA campaign](docs/qa/full-app-qa-2026-10-17/REPORT.txt). Final qualification and installation are pending; the last verified installed build remains 138. Build 137 Store materials remain frozen, and no release asset, upload or Apple approval is implied.

## 0.4.82 (138) — 2026-10-16, workspace zoom setting

- Adds Settings → Access → Workspace zoom. Disabling it locks the current workspace scale across pinch, Command-scroll, keyboard and menu commands; the choice survives restart.
- Cancels pending zoom input without applying another frame. Preview zoom, ordinary scrolling and history navigation remain available.
- [Release notes](docs/RELEASE_NOTES_0.4.82.md). Build 137's App Store pack and readiness evidence remain scoped to that older source.

## 0.4.81 (137) — 2026-10-16, App Store preparation candidate

- Keeps permanent global Search on the Captions tab and logo entry as well as Day and Week. Native navigation/typing regressions preserve Quick Capture drafts and destinations and prevent duplicate history controls.
- Bounds external rich-note images and attachments before native rich parsing, including repeated references, aggregate pixels, dimensions and frame counts. Unsafe rich data remains recoverable; visual export must report rejection rather than omit embedded content.
- Normalizes each eligible project note once per multi-word query and avoids redundant complete text layout for unchanged native geometry callbacks.
- Uses nearest-rank percentiles in both strict zoom fixtures; budgets, workloads and failed evidence remain intact. The QA runner retains partial progress and can explicitly verify an isolated copied-fixture root without changing production storage or assertions.
- Prepares current English listing, review instructions, quick start, policy publication copy, icons and eight native-UI screenshots with fictional data. Business model: completely free, no ads, no in-app purchases.
- Current qualification and installation status: [16 October report](docs/qa/app-store-readiness-2026-10-16/REPORT.txt). Local QA, signed Store validation, policy publication and owner declarations are separate gates; no upload or Apple approval is implied.

## 0.4.80 (136) — 2026-10-16, installed local candidate

- Keeps card selection permanently visible at the upper LEFT across captions, files, images, tasks and collections. Select one or many items for Copy, ZIP export, Archive or Delete; archived captures offer Restore. Original external files stay intact.
- Adds editable rich project notes with formatting, fonts, lists, links, find, undo/redo, pasted or dropped images/files, and drawings embedded as PNG. Autosave and card previews retain the complete document. Editable RTFD export and visual PDF capture copies serve separate purposes; the note is an inline document rather than an unlimited canvas.
- Preserves rich notes through project management, archive/recovery, backup and export. Builds 135 and older cannot preserve the new payload when rewriting workspace data; downgrading after rich editing is unsupported. Create and verify a current-format backup before changing versions.
- Retains the permanent Day/Week global search field and normal native typing from build 135. Selected Release evidence is 20/22 on the earlier source plus 6/6 affected suites after correction, followed by the required 597-check Search input build gate. The original failed receipt is preserved.
- Installs the matching Release app with strict local signature checks and a rollback copy. Live checks verify mixed text/image selection, the four bulk actions, permanent search typing/Back and the project-note editor. Earlier timing, minimum-hardware and Apple signing gates remain open. No binary release, Git push or TestFlight upload is implied. [QA scope and results](docs/qa/selection-notes-2026-10-16/REPORT.txt), [verification receipt](docs/qa/selection-notes-2026-10-16/verification.json).

## 0.4.75 (130) — 2026-10-16, source sync of verified local candidate

- Includes accepted preview-card, compact Tasks/Captions, project/card management and Settings changes since the previous source snapshot. Paused Auto Capture preserves manual robot access; project archiving preserves unfinished drafts.
- Fixes late preview task-title replacement, draft protection during retention, cleanup after shutdown, and Restore/Undo reminder outcome reporting. Extracts shared draft models and adds lifecycle/recovery regressions.
- Records 137/138 combined native suite passes, 112 Python tests, three Store suites, 31 sandbox checks, two Xcode smoke methods and eight actual picker cases. All 24 numeric resource gates pass on the measured host; minimum-Mac and battery acceptance remain open.
- Local installation, strict signatures, app/helper hashes, 701-file prelaunch preservation and paused robot access are verified. The zoom timing gate, first long-document query, AppKit warnings and remaining media/physical/distribution qualification stay open.
- Commits source and documentation only; no binary release or TestFlight upload is implied. See [release notes](docs/RELEASE_NOTES_0.4.75.md) and [current QA evidence](docs/qa/full-local-qa-2026-10-15/REPORT.txt).

## 0.4.43 (98) - 2026-10-06, tested internal TestFlight candidate

- Hides all companion robots and recording signs immediately when Auto Capture is paused, including active and delayed save gestures, hover peeks, corner/island placement and expanded-board decoration. The board remains usable. Timer reminders retain their state and reappear after Resume.
- Routes emitted Pause state before presenter callbacks to prevent a brief stale-state reveal. All11 affected Store Release suites pass against the final frozen source.
- Verifies forward data compatibility using the exact uploaded0.4.31 (86) production core: fictional captures, projects, task metadata, drafts, IDs and original attachment bytes survive upgrade, save and two fresh reopen processes. This does not verify a physical TestFlight replacement. After saving schema 11 data, downgrade to86 is unsupported; back up the archive before updating and use TestFlight Update without deleting the app.
- Includes the recent compact Captions/Tasks/Projects controls, green-to-red priority tags, populated-day weekly view, day/week project picker, selected-item ZIP export, whole-body companion gestures and external-transfer refinements.
- Includes the0.4.42 (97) clipboard/privacy, archive/backup, consent, screenshot-folder, update ZIP and installer hardening. Optional website previews and direct updates retain their documented network behavior; local archives are not separately encrypted. Prior full QA and performance limitations remain qualified in the evidence.
- The latest verified local installation is0.4.42 (97); build 98 is the current source candidate. Its archive compiled to CodeSign but was stopped awaiting protected macOS signing authorization. Build98 has not been uploaded, processed, assigned to a tester group or submitted for public App Store review. The last verified internal tester build is0.4.31 (86).

See [release notes](docs/RELEASE_NOTES_0.4.43.md), [validation summary](docs/qa/testflight-upgrade-0.4.43-98-2026-10-06/validation-summary.json) and [current signing/upload status](docs/qa/testflight-upgrade-0.4.43-98-2026-10-06/status.json).

## 0.4.31 (86) - 2026-10-04, installed local build and App Store preparation

- Adds navigation history and adaptive workspace zoom, with editor/selection/scroll restoration and native input handling. Full QA repairs and platform/performance limits are recorded in the [navigation QA report](docs/qa/full-qa-navigation-2026-10-04/README.md).
- Keeps zoomed typography natural: workspace fonts grow at most 20%, preview geometry retains full scaling, and capture-detail heading/body sizes stay capped. Eight targeted native suites pass; the matching Release app is installed locally. [Typography verification](docs/qa/zoom-typography-2026-10-04/README.md).
- Refreshes the robot-led PDF guide, App Store preparation materials and local marketing source assets.

- Makes active recording unmistakable in the menu bar, even with the board closed or tooltips disabled, and distinguishes Ready/Paused/Off states.
- Corrects privacy wording and adds Store-channel QA with updater network-inactivity checks and an isolated enforced-sandbox smoke harness.
- Prepares current listing/reviewer copy and three native screenshot drafts; 96 native suites have passing results, 90 offline tests and 51 unsigned packaging checks pass. Signed distribution, owner declarations and final-device acceptance remain pending. The local/direct build is installed with matching app/updater hashes, a rollback backup, 221 focused checks and live version/data verification; Auto Capture remains paused. [Local installation](docs/qa/local-update-0.4.31-2026-10-04/README.md). No upload or public release. [Evidence](docs/qa/app-store-preparation-2026-10-04/README.md).


## 0.4.30 (85) - 2026-10-04, installed local candidate

- Makes previously inactive comment captions draggable as their exact full text, preserving whitespace and Unicode. Recognized-text captions drag the saved original rather than their truncated excerpt.
- Adds full-capture dragging to detail/inspector display titles and saved-task labels. Expanded batch and hourly headers now transfer their complete collections, just like collapsed cards.
- Preserves text editing and body selection, independent copy/collapse/completion controls, the general clipboard and all saved originals. Passes 1,753 checks across 13 suites, including mounted production surfaces and cross-process native payload reads. Physical external-app/browser drops remain pending manual verification. [Verification and remaining external-drop limits](docs/qa/outgoing-drag-verification-2026-10-04/README.md).

## 0.4.29 (84) - 2026-10-04, installed local candidate

- Replaces the Auto Capture sparkle icon with a red record dot inside a thin ring. The dot grows from 8 to 16 points and makes two gentle alternating hops while a capture channel is running.
- Stops motion when paused, waiting for access, hidden or detached. Reduce Motion keeps the active dot large and stationary. Compositor animation avoids repeated timeline updates.
- Retains setup/pause/resume, the 40×34 hit target, keyboard focus styling, tooltips and the accessible capture status. [Native recording-control QA](docs/qa/auto-record-button-2026-10-04/README.md).

## 0.4.28 (83) - 2026-10-04, installed local candidate

- Restores Search typing focus after immediate and animated opening, reopening, and clearing the query. Command-V and native Paste recover the query editor when a Search control owns focus, while other text editors keep their normal paste behavior.
- Moves global Search from Space to K (Control–Option–K by default), avoiding macOS input-language switching, and checks enabled system shortcuts before registration. Saved modifier choices are preserved; conflicts are reported in Settings.
- Adds 65 native Search input regressions, including selection-aware paste, refinements, wrong-window protection, and proof that Search paste never saves a capture.
- Completes all 93 registered native Release suites, 39 media checks, 16 native render modes, walkthrough/privacy/animation checks, and 85 offline Python tests. Repairs outdated fixtures, the temporary Search test app launcher, render-script dependencies, and Xcode fixture database cleanup.
- Verifies a frozen candidate that preserves the separate, ongoing tutorial work in the shared source tree. [Full QA, local installation evidence, and limits](docs/qa/full-qa-2026-10-04/README.md).

## 0.4.27 (82) - 2026-10-03, prepared locally; installation pending

- Gives project cards distinct Task, Note and Capture badges and treatments: task status rails/checklists, warm ruled project notes, and neutral captured-content previews.
- Preserves large file/image previews after task conversion. Square task completion controls remain separate from circular multi-selection, with clear completed styling.
- Keeps role labels visible in compact view and light/dark appearances. Original content and project-colored frames are retained.
- Passes 852 existing regression checks and 263 dedicated card checks against the retained tested native module. Another chat changed robot sources during the app build; the build stopped and the installed 0.4.26 app was preserved. Combined-source QA and installation remain pending. [Evidence](docs/qa/project-card-types-0.4.27-2026-10-03/README.md).

## 0.4.26 (81) - 2026-10-03, project header cleanup

- Shows the project name once in its dropdown, with a quiet whole-project item count beneath it. Removes the repeated folder/title row and “One place for your project” tagline, leaving more room for previews.
- Keeps Search, the single scoped Export action, and Project actions on one compact row. Long names and the minimum-width window remain usable.
- Shares the grid's membership rules with the header count: current parent-task ownership, active captures, and one nonempty live note; filters and selection do not alter the total.
- Passes five focused native Release suites (921 checks). [Verification](docs/qa/project-header-0.4.26-2026-10-03/README.md).

## 0.4.25 (80) - 2026-10-03, installed local candidate

- Ships the preview-first named-project workspace with larger previews, subtle project-color frames, fewer permanent controls and responsive grid/compact layouts. Includes live project notes and inherited task attachments without duplicating them.
- Adds visible-only multi-selection, per-project saved ordering, range selection and scoped search. File previews open saved originals; titles open details.
- Converts selected captures to tasks atomically while preserving original content and inherited ownership. Guarded batch undo remains valid after ordering changes and protects later task edits.
- Copies native items or an ordered readable summary. Complete project and selected-item ZIP exports include originals, text, links, task metadata, notes, a manifest and content hashes; missing files abort, and existing destinations are never overwritten.
- Preserves native viewport recycling and stable row groups during incoming captures. Passes 16 focused Release suites (1,630 checks), including a 1,000-item project fixture and native auto-capture responsiveness checks.
- Installs with a recoverable prior-app backup, matching source/build/installed executable hashes and strict signature verification. Live project selection controls respond; Auto Capture stays paused. No remote Git push, public release or App Store submission. [Verification](docs/qa/project-workspace-0.4.25-2026-10-03/README.md).

## 0.4.24 (79) - 2026-10-03, installed local candidate

- Keeps a held project sign visible throughout enabled project Auto Capture, with fixed 10-point text. Pointer departure no longer dismisses the robot; switching both channels off clears the sign.
- Retains the project with a Paused status, updates on destination changes, and reports ready/access states accurately. Expanded chrome and the waiting timer robot retain the project name.
- Keeps the camera-island recording robot below the hardware with connected arms and grips; transparent margins remain click-through. Saved-capture feedback no longer replaces the project board.
- Passes 11 focused native Release suites, including 84 new controller/render checks. Installs and verifies the local bundle with a previous-app backup; live active/paused states pass and the original paused preference is restored. [Verification and scope](docs/qa/project-recording-sign-2026-10-03/README.md).

## 0.4.23 (78) - 2026-10-02, installed local candidate

- Merges newly committed captures into the ordered feed once, preserving live object identities and unchanged trash instead of reloading the complete repository after each automatic capture.
- Defers full day/week export grouping and text formatting until the user invokes an export or copy action; menu availability uses the same eligibility rules with an early-exit check.
- Publishes tooltip geometry only for hovered, focused or explicitly presented controls; capture-copy and content-trail controls no longer subscribe to unrelated application-state changes.
- Moves Explorer's rich capture cards into a native viewport-scoped list, retaining stable row identities. A bounded native anchor preserves the cards being read during incoming captures and releases immediately for deliberate navigation or resizing.
- Restores actual keyboard focus on the selected Explorer card so Up/Down navigation works through recycled rows and Return opens the correct capture.
- Gives deliberate type/date regrouping a fresh native table and restores the selected capture. Ordinary capture insertion retains the existing table. A remaining non-fatal row-height warning was traced inside AppKit during forced test layout; it is documented, not claimed eliminated.
- Passes the final 1,000-capture stress run: all receipts reopen and all 200 previews complete. Maximum main-queue delay falls from 1.672447 to 0.350280 seconds; peak observed RSS from 830,554,112 to 235,372,544 bytes. Capture mix, timing limits and measurement methods remain unchanged; the harness now verifies it scrolls the current table after regrouping.
- Passes all 77 registered native Release suites, 77 offline Python tests, 30 static packaging checks and 13 draft metadata checks. Installs and verifies the source-bound local app, backs up the previous bundle and checks live Settings/Explorer navigation without editing captures or capture preferences. No commit, push, public release or App Store submission. [Verification and known limits](docs/qa/performance-0.4.23-2026-10-02/verification.json).

## 0.4.22 (77) - 2026-10-02, local candidate

- Hardens the Explorer lazy-layout path sampled in the frozen Auto Capture app: flat stable row identities, a single responsive action subtree and no publication when already-empty feedback is dismissed.
- Adds a background-watchdog regression covering 128 fictional automatic captures in the production robot window, delayed previews, selected-item preservation, scrolling/resizing, and close/reopen/reversal.
- Passes twelve targeted Release suites plus the final 114-check native-host stress run. Synthetic pre-fix baselines also passed; the exact live hang was not deterministically reproduced. [Evidence and limitations](docs/RELEASE_NOTES_0.4.22.md).
- Stops the unresponsive process, installs the verified Release build with the old bundle backed up, and verifies live Settings/Explorer scrolling and expand/restore. Saved captures and preferences are not edited; Auto Capture remains paused. No commit, push or public release.

## 0.4.21 (76) - 2026-10-02, local candidate

- Reworks full-view opening and closing around a readable enlarged robot: preparation, articulated hands, workspace reveal, compact gathering and a shrinking return to the island or corner.
- Shares the island's canonical neck, chest, intake and feet; keeps the face uniformly scaled and replaces the old tall split-panel body with transparent perimeter rails.
- Synchronizes all transition tracks and preserves presented geometry, arm paths, expression and opacity across rapid reversals; fixes transformed rail-mask calculation and hidden-content flashes.
- Uses the visible robot's current position for moving-island handoffs, including mirrored perches, and pads the native transition stage without resizing hosted content per frame.
- Retains Quiet mode, Reduce Motion, stable resize geometry and existing capture/search behavior. [Motion release notes](docs/RELEASE_NOTES_0.4.21.md).
- Installs and verifies the ARM64 Release app locally after focused native motion/window checks; the previous app bundle is backed up. No commit/push, public binary release or Store submission.

## 0.4.20 (75) - 2026-10-02, local candidate

- Adds independent project/Unfiled and all/day/week/inclusive-range controls to Search, with contextual Command-K and an explicit Search everything reset.
- Keeps query refinements across result navigation and restores originating work on Back. Task attachment membership and searchable project metadata follow the live parent, including moved and unfiled tasks; source filters use the same resolved labels as Explorer.
- Adds bounded, local-only Word `.docx` main-body ZIP/XML text extraction and targeted migration of old DOCX indexes without re-OCRing unchanged images/PDFs.
- Preserves completed v1 text indexes when reopening and restoring older archives; only DOCX needs the newer extractor version. Invalid and future index versions still fail safely without rewriting the store.
- Centers long document snippets around matching words instead of omitting distant hits; labels scratchpad dates as edited dates. Project/date/source boundaries also apply to optional nearby context.
- Installs and verifies 0.4.20 (75) locally after all 75 registered Release suites pass. Verification and format limitations: [search release notes](docs/RELEASE_NOTES_0.4.20.md). No binary publication or App Store submission.

## 0.4.19 (74) - 2026-10-02, local candidate

- Aligns the board, native reveal mask and metal rim to one continuous rounded-corner profile; removes the mismatched circular host clip and fills gaps in the corner rim.
- Updates custom vector/mask backing scales when attaching or moving between displays, without rasterizing the interactive board.
- Draws the continuous rim as a hollow vector fill instead of compositing another full-window gradient and mask.
- Makes every visible edge grabbable, with wider transparent-gutter targets and shallow inside padding; connects the card corners to the physical outer window corners.
- Shares resize geometry with cursor regions and preserves header button/project-picker click areas, central chrome dragging, minimum sizes and expand/restore behavior.
- Keeps the original cancelable robot shrink/fade and four-subpath torso-fill choreography. Capture data and preferences are not part of this window-only change.
- Prepares current App Store privacy resources, friendly listing/reviewer copy, native screenshot drafts and packaging checks. All 73 registered Release suites, 39 media checks, 77 offline Python tests and 51 unsigned Store packaging checks pass; signed distribution/runtime verification and owner declarations remain pending. [Preparation evidence](docs/qa/app-store-2026-10-02/README.md). This is not a binary release or Apple approval.
- Publishes the approved source, guide/copy and QA docs to GitHub main; verifies the corrected public privacy policy by HTTP status and exact source hash. [Publication receipt](docs/qa/app-store-2026-10-02/publication.json). Downloads and the installed app are unchanged by this push.

## 0.4.18 (73) - 2026-10-02, local candidate

- Limits brief in-app notification banners and robot message popovers to two seconds, using monotonic deadlines and cancelable presentation receipts.
- Times out reminder feedback, successful detail/scratchpad saves, clipboard cleanup confirmations, and trail/source/export operation messages without erasing underlying diagnostics or saved data.
- Restarts the deadline for repeated identical messages; old expiry callbacks cannot dismiss a newer message, and expired banners no longer reserve window height.
- Fixes export success-to-failure dismissal races and repeated identical export feedback in the main banner.
- Keeps unsaved-form errors, recovery controls, Undo, in-progress/state indicators and the click-to-dismiss task alarm persistent. System notification duration remains controlled by macOS.

## 0.4.17 (72) - 2026-10-01, local candidate

- Redesigns Explorer capture cards around a large, full-width fitted preview, with the title and original capture date/category beneath it and compact sibling actions.
- Keeps images, video stills, PDF/document pages and visual captures promoted to tasks preview-led; text-only notes and files without a preview remain compact.
- Preserves project-leading labels and frames, attachment inheritance, task controls, selection/keyboard navigation, drag transfer and recoverable removal.
- Reuses the bounded background thumbnail cache without row-level original-file reads, native media players or network requests.

## 0.4.16 (71) - 2026-10-01, local candidate

- Announces successfully saved task focus-timer expiry with a slightly larger canonical robot, an island leap, a visually ringing alarm clock and a sign containing the task's first three words.
- Keeps the alert visible until the robot is clicked or pressed through accessibility, then shrinks and returns it home. Expiry pauses the focus timer at zero without completing the task; acknowledgement does not restart the timer or edit task data.
- Queues separate timer expiries, including repeated runs of the same task; preserves unacknowledged alerts across manual robot interaction and display changes.
- Gives the timer independent island ownership so Auto Capture cannot overlap it; board-open expiry appears immediately without changing navigation.
- Uses static silent presentation for Quiet mode and Reduce Motion, with no audio, notification permission or per-frame application timer. Shutdown cancels pending expiry and return callbacks.

## 0.4.15 (70) - 2026-10-01, local candidate

- Gives collapsed hourly collections and minimized file batches a large, responsive mosaic of up to four real local previews, with a truthful overflow badge and readable text/file fallbacks.
- Places capture count and immutable saved date/time directly beneath the previews; keeps capture totals distinct from automatic action counts, including filtered collections and promoted tasks.
- Keeps one collection-expansion target, full batch copy, existing details/reminders/removal controls, stable hourly scroll identity and persisted batch collapse state.
- Reserves preview-led summary height in native window sizing and reuses the bounded background thumbnail cache; collection previews do not start players or contact websites.

## 0.4.14 (69) - 2026-10-01, local candidate

- Replaces the flat close with a 0.78-second inward fold, compact robot pose and final shrinking tuck/fade toward its island or screen-corner home.
- Fixes a Core Animation key collision that replaced the live content's shrink transform with its fade; content, outline and robot body now contract together.
- Grows the temporary metallic torso fill smoothly instead of flashing a full-size backing plate, and preserves presented opacity/mask state when reopening late in the close.
- Keeps the 0.14-second static Reduce Motion fade, final-size hosted content, cancelable generations and exactly-once closing cleanup.

## 0.4.13 (68) - 2026-10-01, local candidate

- Removes the manual add-paste plus button from capture trails and the alternate Record a paste form from the history popover.
- Keeps original source information, existing paste receipts and correction of legacy manually recorded entries; opening or copying a capture does not invent a paste event.
- Includes the tooltip, robot, preview-click and timestamp improvements. Installed and verified locally after the older app was force-quit with explicit permission; its previous bundle was backed up.

## 0.4.12 (67) - 2026-10-01, local candidate

- Restores visible hover labels using real control anchors, including the redesigned header and capture actions; labels wrap and stay inside the window without intercepting clicks.
- Makes Settings → Appearance → Show tooltips apply immediately to the board, popovers, sheets, island robot, drag handles and menu-bar status icon. Existing saved choices are preserved; the default is enabled.
- Cancels delayed or visible help when disabled, hidden, removed or navigating; keyboard/accessibility labels remain available independently of visual tooltips.
- Includes pending robot, preview-click and timestamp improvements; installation still requires a safe exit from the older running app.

## 0.4.11 (66) - 2026-10-01, local candidate

- Uses one canonical Quiet Orbit head renderer for the island robot and full application frame: angular metallic shell, polygon visor, rectangular mint eyes, scanlines and the same mouth/seam details.
- Removes the old frame's bin lid, handle and separate dark pupils; matches its shell and articulated limbs to the island's metal/silver palette.
- Preserves head proportions during expansion and retains native gaze, blink, resizing, click-through, content transparency and Reduce Motion behavior.
- Uses the native island robot in empty states rather than a legacy SVG and a second face; sleepy motion remains visible-only and bounded.
- Includes pending preview-click and timestamp improvements from 0.4.9–0.4.10; local installation still requires a safe exit from the older running session.

## 0.4.10 (65) - 2026-10-01, local candidate

- Enlarges the capture page's original date and time from 11-point muted text to 16-point medium-weight, high-contrast text.
- Shows the original date and time before the category on daily, weekly, project, Explorer and grouped capture cards.
- Keeps timestamps tied to the original capture day and recorded UTC offset, including after edits or time-zone changes.
- Includes the pending click-to-open file preview behavior from 0.4.9; local installation is pending a safe exit from the unresponsive running app.

## 0.4.9 (64) - 2026-10-01, local candidate

- Clicking a file preview on its capture page opens the saved original in the default macOS application.
- Explorer's inspector uses the same click-to-open behavior, with keyboard and accessibility activation.
- PDFs show a fitted page and videos show a playable-file thumbnail; full document navigation and playback open in the original application's window.
- Preserves background image loading, validated archive paths and existing missing-file feedback.

## 0.4.8 (63) - 2026-10-01, local candidate

- Removes repeated full-text normalization from ordinary Explorer browsing and shares one query result across each view update.
- Reuses immutable original-text search data while keeping edited titles, comments and indexed text immediately searchable.
- Loads dated-file lists, daily previews and downsampled capture images away from the UI thread; image reuse is bounded and tracks file replacements.
- Lets stationary robot gaze settle and skips unchanged window geometry and click-through updates.
- Retains project colors, automatic project routing and the waving project sign from build 62.

## 0.4.7 (62) - 2026-10-01, local candidate

- Promotes Projects in the primary navigation and moves project identity above capture content.
- Adds project colors, including color selection during creation, later color changes and a matching frame around cards in the active project.
- Routes new Auto Capture items directly to the selected project and gives the robot a color-matched project sign that waves for each save.
- Removes redundant or inert visible controls while preserving the useful menu, keyboard and accessibility paths.
- Keeps existing archives compatible: project colors and automatic-capture destinations are additive, optional metadata.
- Public testing release remains gated on complete local verification, Apple signing and notarization; see the [candidate notes](docs/RELEASE_NOTES_0.4.7.md).

## 0.4.6 (61) - 2026-10-01, local candidate

- Includes the pending Inbox Day / Week calendar and Quiet Orbit robot redesign.
- Fixes relocated capture feedback, stale reminder draft recovery and invisible shelved task attachments.
- Binds the embedded updater executable to the Release receipt before public signing.
- Updates the guide and privacy wording; preserves visible trash, window resizing and Explorer.
- Public testing release remains gated on Apple signing and notarization; see the [candidate notes](docs/RELEASE_NOTES_0.4.6.md).

## 0.3.18 — 2026-09-24

- Moved a compact **Get updates** card to the top of Settings so the installed version, update status, and controls are visible immediately at the 380-point window size.
- Kept **Check for updates**, conditional **Download & install**, progress, failure and success states, while adding complete accessibility labels and an always-visible latest GitHub release link to direct builds.
- Added permanent GitHub download URLs for the recommended installer/update and direct Apple Silicon packages.
- Added verified release staging that creates byte-identical stable aliases, plus a GitHub release workflow that restores those aliases whenever a release is published.

## 0.3.17 — 2026-09-24

- Added a clearly labeled **Quit DaBin** action at the bottom of Settings, with a power icon, tooltip, and complete accessibility label and hint.
- Routed the action through the native macOS termination flow so removal, active input, and unsaved-draft checks still apply before every window and background service shuts down.
- Verified that termination stops Auto Capture clipboard polling and screenshot-folder monitoring and prevents any later automatic capture from committing.
- Added a separate Apple Silicon manual-install package alongside the verified GitHub update/installer package, with both installation paths targeting `~/Applications/DaBin.app`.
- Published both packages, completed the public 0.3.16 → 0.3.17 in-app update, directly installed the standalone package, and confirmed the Settings action leaves no DaBin process running while local data and preferences remain unchanged.

## 0.3.16 — 2026-09-24

- Replaced the text Daily/Weekly segmented control with matched purple `1` and `7` calendar icons.
- Reused the action/filter icon language: 15-point symbols, 40 × 34-point targets, 30-point selected and hover circles, pressed feedback, focus rings and 220 ms tooltips.
- Kept both modes accessible as individually labeled buttons with selected state, left/right keyboard switching and stable identifiers, while reducing the control from 92 to 80 points for the narrow header.
- Published and installed 0.3.16 through DaBin's verified updater; live Daily/Weekly interaction, the real hover label and current-version check passed while the archive, preferences and Desktop link remained unchanged.

## 0.3.15 — 2026-09-24

- Moved Settings tooltip hover tracking from the menu's inner icon label to the outer native Menu, so the gear receives the same delayed hover label as the other header icons under real macOS hit testing.
- Left the other ten action and filter tooltips, their timing, keyboard-focus behavior, accessibility names and the paired 280 × 34-point row geometry unchanged.
- Superseded 0.3.14 after its public release and successful in-app installation: live pointer QA found this Settings-only hover gap after publication.
- Published and installed 0.3.15 through DaBin's verified updater; live pointer QA passed and the existing archive and preferences remained byte-identical.

## 0.3.14 — 2026-09-24

- Added compact custom hover tooltips to all five primary actions and six content filters, with short visible labels and complete accessibility names.
- Showed each tooltip after a 220 ms hover delay, exposed the same label for keyboard focus, dismissed it on click and cleared it after pointer and focus leave.
- Kept the existing 280 × 34-point action and filter row geometry unchanged, with representative light and dark render coverage and targeted interaction tests added for release verification.
- Published and installed the release successfully through DaBin's verified updater; subsequent live pointer QA exposed the Settings-only menu-hover gap corrected in 0.3.15.

## 0.3.13 — 2026-09-24

- Aligned the primary-action and filter controls as two visually identical compact rows with the same 280 × 34-point footprint.
- Standardized every row control on a 15-point SF Symbol in an 18-point canvas, a 40 × 34-point target and a 30-point circular selected or hover surface.
- Distributed the five primary actions between the same outer edges as the six filters while preserving every action's order and behavior.
- Kept the compact Daily and Weekly headers aligned at narrow width in both light and dark appearances.

## 0.3.12 — 2026-09-24

- Added an anchored Weekly Search menu with an explicit seven-day picker and separate **Search Day** and **Search Week** actions.
- Added Weekly export choices for **Copy Day**, **Download Day**, **Copy Week** and **Download Week**, with matching deterministic UTF-8 output for each copy/download pair.
- Kept search aligned with the active content filter and same-day neighboring context while making downloads include every stored action in their selected day or fixed seven-day range.
- Included empty dates in the day picker even when Weekly hides their columns, preserved the selected week and feed state, and returned scoped Search to Weekly.
- Added keyboard shortcuts, focus treatment, accessible names, empty-state disabling and scope-specific success or failure feedback to both action popovers.

## 0.3.11 — 2026-09-24

- Rebuilt the successful Auto Capture confirmation as a single polished anticipation, entrance, reaction and exit timeline that lives against the Mac camera island.
- Added twelve shuffled robot celebrations with no repeat among the previous three, plus subtle timing, gaze and entrance variation.
- Kept rapid captures in one click-through panel: the current reaction finishes once while a compact `×N` badge updates immediately.
- Added a dedicated Reduce Motion sequence with a short static peek, success check and gentle fade, with no sound.
- Anchored the popup to the real camera-island rectangle when macOS reports one, retained a safe built-in fallback and kept external-primary placement at the top-right.

## 0.3.10 — 2026-09-24

- Added a dedicated **Text** filter immediately before Links in the centered filter row.
- Used DaBin's existing aligned-text SF Symbol and purple filter treatment, with the tooltip and accessible name **Copy/paste text**.
- Limited the filter to copied, pasted or dragged plain text, excluding links, tasks and document files.
- Applied the filter consistently to Daily, contextual Search, Weekly and automatic hourly groups without changing active Weekly dates.

## 0.3.9 — 2026-09-24

- Removed empty dates from Weekly while preserving the complete seven-date navigation range.
- Counted carried tasks and reminder-day tasks as activity so the dates where they appear remain visible.
- Sized the Weekly panel to its active date columns and kept a completely empty range at the compact bored-robot view.

## 0.3.8 — 2026-09-24

- Added **Export Day** between Search and Notifications with **Copy Day** and **Export Text File** actions.
- Exported the complete selected calendar date in chronological order, independently of the active content filter, with timestamps, types, source applications and available text.
- Preserved multi-item capture boundaries in the export, added clear image placeholders when no caption or OCR text exists, and made clipboard and file output byte-for-byte equivalent UTF-8 text.
- Added empty, success, cancellation and failure handling, plus keyboard shortcuts, focus treatment, accessible labels, Escape dismissal and outside-click dismissal for the export popover.
- Rebuilt Daily and Weekly navigation as three compact rows for navigation, primary actions and filters, removing the previous vertical dead space while retaining narrow-window behavior.
- Restyled Add, Search, Export Day, Notifications and Settings with the filter icon language, kept their rows centered on one axis, and preserved the neutral independent window-close control.

## 0.3.7 — 2026-09-24

- Replaced the Daily and Weekly header's three-dot options icon with an outline settings wheel.
- Matched the wheel's size, colour and hit area to the adjacent task, search and reminder icons.
- Renamed the control's help and accessibility label to **Settings and options** while preserving its existing menu actions.

## 0.3.6 — 2026-09-24

- Replaced flat separators on individual caption cards with thin, continuous rounded frames in Daily, Search and Reminders.
- Kept the stronger theme-colour outline for carried tasks while giving ordinary cards a quiet neutral frame in light and dark appearances.
- Preserved the existing hourly-action frame without adding a competing nested outline, and adjusted compact panel sizing for the new card spacing.

## 0.3.5 — 2026-09-23

- Added opt-in **Auto Capture** under Settings → Capture, off by default, for future clipboard changes and new screenshots written to a user-selected folder.
- Added visible enabled, paused, permission and exclusion states; a quick Pause command; and default exclusions for DaBin and common password managers.
- Stored automatic action origin, timestamp, content and best-effort source-application metadata in the existing local archive, with cross-channel image duplicate suppression and no automatic website-preview requests.
- Grouped the fourth successful automatic action in a fixed local clock hour into one expandable summary with a stable count and accessible minus control.
- Added a passive success robot on the hardware primary display, with safe-area placement, burst counting, screen-capture exclusion and Reduce Motion support.
- Preserved immediate cancellation on Pause or Off, prevented pre-existing clipboard and folder contents from importing, and withheld success confirmation for failed or partly failed actions.

## 0.3.4 — 2026-09-23

- Superseded 0.3.3 and carried forward its compact **Daily / Weekly** segmented control, selected-date anchoring, filter and scroll continuity, drafts, panel transition and Reduce Motion behavior.
- Replaced the sandbox-incompatible updater launch-argument handoff with a private, one-use document beside the verified ZIP.
- Made the installer validate the document owner, permissions, schema, package name, location and SHA-256 before consuming it and independently checking the package as before.
- Kept the local capture archive outside the update flow and unchanged during installation.

## 0.3.3 — 2026-09-23

- Replaced the separate Today and This Week actions with one compact **Daily / Weekly** segmented control.
- Anchored Daily → Weekly to the selected day and made Weekly → Daily return without resetting the selected date, type filter, Daily scroll position or unsaved drafts.

This release is superseded by 0.3.4 because its direct updater still relied on launch arguments that macOS does not deliver from the sandboxed caller.

## 0.3.2 — 2026-09-23

- Requested a fresh embedded-updater instance to avoid helper-process reuse; later live QA showed that sandboxed LaunchServices still discarded the ZIP path and SHA-256 arguments, so 0.3.4 replaces this transport.
- Added the underlying updater error to the native failure alert instead of showing only a generic heading.

## 0.3.1 — 2026-09-23

- Added **Settings → Your quiet corner → Below camera island** for Macs with a built-in camera island.
- Used macOS screen safe-area and auxiliary top-region geometry to place the robot below the real camera cutout; displays without that geometry continue using their corners.
- Rebuilt the transient robot as a native character that peeks in, follows the pointer, welcomes a drop, digests a capture and reacts to successful, partial and failed saves.
- Added quiet idle blinks, glances and shrugs while the robot is visible, with animation work stopped when it hides.
- Respected the macOS Reduce Motion setting by keeping the robot's expressions while removing positional, repeated and keyframed movement.
- Kept the robot-home choice in a local app preference, separate from captures and the movable Daily-board position.

## 0.3.0 — 2026-09-23

- Added a user-initiated GitHub Releases update check in Settings and the app menu.
- Added verified in-app download using a fixed HTTPS origin, exact size and SHA-256 checksum.
- Embedded a signed update helper in direct builds; it confirms, re-verifies, backs up, replaces and relaunches DaBin while preserving the local capture archive.
- Kept the direct update downloader and helper out of the Mac App Store build path.
- Added dark mode and transparency controls.
- Grouped files received in one paste or drop into one caption card.
- Updated the one-page PDF guide and privacy documentation.

## 0.2.2 — 2026-09-23

- Added dark mode and board opacity settings.
- Added grouped multi-file capture cards.
- Completed the local update package and expanded release QA.

Earlier implementation history is recorded in [native/IMPLEMENTATION_NOTES.md](native/IMPLEMENTATION_NOTES.md) and [native/QA_RESULTS.md](native/QA_RESULTS.md).
