# DaBin

DaBin is a native desktop buddy for Apple Silicon Macs running macOS 14 or later. Save ideas, links, images and files, keep them with projects, and turn useful captures into tasks. Storage, document text extraction, OCR and search run locally on your Mac.

**Current source candidate: 0.4.89 (145), final qualification pending.** Active recording into a named project keeps the regular robot holding the project-name sign. Task-alarm presentation waits while that recording owns the robot; pending reminders and focus-completion receipts remain available in Reminders. Ending named-project recording releases that ownership when the existing pause, workspace and interaction conditions allow it. Source-bound results belong to the [current report](docs/qa/recording-sign-2026-11-01/REPORT.txt) and [release notes](docs/RELEASE_NOTES_0.4.89.md). Actual installed version, material parity and release status are recorded in that report. DaBin is completely free, with no advertising or in-app purchases. The [build 137 App Store materials](docs/app-store/submission-pack-0.4.81-137-2026-10-16/README.txt) remain frozen historical assets; binary distribution and TestFlight need their own verified receipts.

## Capture, plan and organize

- **Projects** brings captures, files, tasks, task attachments and live project notes together. Choose **Manage projects…** below **New project…** in the project menu to rename, archive, restore, move all content, remove a project, or delete its contents into Recently Deleted. Archiving preserves unfinished drafts; it does not require clearing them first. Moving combines project notes while preserving destination content. Removing a project moves its content to Unfiled.
- **Tasks** keeps **Today**, **Upcoming** and **Completed** beside the current project or **All projects** dropdown. Common actions stay visible; optional planning details expand when needed. Planned work, deadlines and notification reminders remain separate. Original content, previews, attachments, checklists and unfinished edits survive task conversion and restart.
- **Captions** provides Daily and Weekly views, content filters and quick capture. Every card keeps its selection button visible at the **upper LEFT**, including files, images and tasks. Select one or many items for **Copy**, **Export ZIP**, **Archive** or **Delete**; Select all remains available. More actions sit above the full-width content. Image, PDF and screenshot previews keep the content visible; **Open original folder** reveals the saved file. Unsupported formats use a file fallback.
- **Project notes** support rich text, fonts and formatting, lists, links, find, undo/redo, pasted or dropped images/files, and an inline drawing made with a mouse or trackpad. Notes autosave locally and their cards preview formatting and embedded content. Export an editable RTFD document or save a visual PDF capture; Make task can reuse that copy. The document uses inline attachments rather than an unlimited spatial canvas.

Open a capture to view its content in a larger canvas. Native image/PDF/document previews support the available zoom, fit, page and pan controls. Large image views request bounded resolutions as the visible area changes. The current timing and visual qualification limits are recorded in the QA report.

**Captions, Day and Week always show the global search field**, before typing. Use it, **⌘K** or the configured global shortcut to find saved content; Back restores the calendar, selected dates and Quick Capture draft. Optional project, type, source and date filters refine results. Saved screenshots, image OCR, PDF text, supported plain text/RTF and Word `.docx` main-body text can be searched locally. Search does not scan every file on the Mac or send documents to an external AI service. [Search verification](docs/qa/permanent-timeline-search-2026-10-16/README.md), [format limits](docs/RELEASE_NOTES_0.4.20.md).

## The robot and Auto Capture

Launching or reopening DaBin opens its main window. **⌘⇧V** focuses the purple robot; click it or press Return to open DaBin. The manual robot remains available while Auto Capture is paused, including manual hover/paste/drop access. Pause continues to stop automatic clipboard/screenshot monitoring, recording feedback and automatic timer-alarm presentation. Running timer state is preserved for Resume. Recording into a named project shows the regular robot holding that project name. Pending task alarms wait until recording ends and the usual presentation conditions allow them; reminders remain accessible in Reminders.

Automatic **Clipboard** and **Screenshots** capture are independent opt-in choices, both off by default. Screenshots require a folder selected in the macOS picker. Choose a dedicated folder because new images there are treated as screenshots. Enabling a channel establishes a baseline rather than importing existing clipboard or folder contents. Pause/Resume controls the selected channels together. Quiet mode and macOS Reduce Motion limit decoration.

Source-app attribution and clipboard privacy markers are best effort. Manual website previews are optional and off by default; automatic links do not request them. The direct build's update checks are user initiated. These optional features can contact external hosts. Captures and backups have no separate app-level encryption, and another service may sync a folder you choose. [Privacy policy](native/Resources/PrivacyPolicy.md).

## Files, recovery and backups

Drag cards into other apps using native macOS content and verified outgoing file copies. The receiving application decides which formats it accepts. **Open original folder** locates DaBin's saved copy; importing, moving or removing a card keeps files at their original source locations.

Archive cards or projects to hide them without deleting their content. Deleted captures, task families and project contents go to **Recently Deleted**, with restore and supported Undo. Permanent deletion has its own confirmation. A `.dabinbackup` package includes metadata, originals, readable records, workspace notes and deleted captures; restore verifies it and adds missing content while rejecting conflicts. Device preferences and unfinished draft recovery are kept separately on this Mac.

**Rich notes require build 136 or newer.** Builds 135 and older do not preserve rich-note data when rewriting the workspace; downgrading after rich-note editing is unsupported. Create and verify a current-format backup before changing versions.

Settings groups appearance, robot/shortcuts, capture, local storage/search, privacy and update controls. Settings → Access → **Workspace zoom** locks the current app scale while keeping image/document preview zoom available. See the [native guide](native/README.md) for detailed flows, the [architecture](native/ARCHITECTURE.md) for code ownership and the [debugging guide](native/DEBUGGING.md) for operation traces and recovery boundaries.

## Current QA status

**Build 145 requires final source-bound qualification; App Store readiness is determined by the current report and outstanding owner/distribution gates.** The [central report](docs/qa/recording-sign-2026-11-01/REPORT.txt) owns final source/version identity, actual Direct/Store and tooling results, native input, strict timing, resources, Sandbox, Xcode, installation and live checks. Failed, interrupted and rejected experiments stay distinct; an unlocked session does not waive keyboard assertions. Tests use fictional data, not the personal archive.

Strict zoom limits remain 50 ms input-to-layout and 33 ms runloop p95 with nearest-rank aggregation and all samples retained. Long-document responsiveness, native List warnings and archive/save behavior need their own current-source evidence. Reference-Mac/macOS 14, physical display/sleep/accessibility, controlled battery, exact Apple-signed product validation, public policy parity and owner/Connect declarations remain separate gates.

The [17 October build 139 campaign](docs/qa/full-app-qa-2026-10-17/REPORT.txt), [build 138 setting checks](docs/qa/workspace-zoom-setting-2026-10-16/REPORT.txt), [build 137 checkpoint](docs/qa/app-store-readiness-2026-10-16/REPORT.txt) and earlier dated reports retain their original source scope. They do not qualify changed build 140. The frozen [build 137 screenshots and materials](docs/app-store/submission-pack-0.4.81-137-2026-10-16/README.txt) use fictional data; compare or recapture against the final signed candidate. A materials ZIP is not an uploadable signed app.

## Build and test

Use Apple Command Line Tools on an Apple Silicon Mac:

```sh
cd native
./scripts/build.sh
./scripts/test.sh
python3 scripts/generate_project.py --check
```

The optimized local app is written to `native/build/DaBin.app`. Full native UI QA needs an unlocked macOS session. The generated Xcode project supplies the Store build path; the local direct build and Apple distribution acceptance are separate. [Release process](docs/RELEASING.md), [Store readiness](native/APP_STORE_READINESS.md).

## Downloads and updates

Source publication does not create release assets. The [GitHub Releases page](https://github.com/RoeyAsterix/DaBin/releases) describes published versions; its permanent [update ZIP](https://github.com/RoeyAsterix/DaBin/releases/latest/download/DaBin-Latest-Update.zip) and [Apple Silicon ZIP](https://github.com/RoeyAsterix/DaBin/releases/latest/download/DaBin-Latest-AppleSilicon.zip) follow the latest published release, not this local candidate.

The direct build checks GitHub only when requested in Settings. It validates update size, checksum, archive contents and publisher identity before the bundled helper asks to replace the app, preserves the prior installation and supports guarded rollback. Store builds use Apple's update channel. General direct distribution requires Developer ID signing and notarization; this campaign produced a local ad-hoc-signed build.

## Documentation and repository scope

[Documentation index](docs/README.md) · [Changelog](CHANGELOG.md) · [Current QA campaign](docs/qa/production-ready-2026-10-17/REPORT.txt) · [Debugging guide](native/DEBUGGING.md) · [Build 138 feature QA](docs/qa/workspace-zoom-setting-2026-10-16/REPORT.txt) · [App Store checkpoint QA](docs/qa/app-store-readiness-2026-10-16/REPORT.txt) · [Historical quick guide](docs/DaBin-Quick-Guide.pdf).

The repository includes native source, resources, tests, release tools, design history and selected synthetic QA evidence. Generated apps, ZIPs, compiler caches, personal captures, private backup inventories and signing credentials stay local. Historical reports keep their original date/scope; the current QA index explains refreshed legacy-path fixture outputs. No open source license has been granted.
