# DaBin

DaBin is a native desktop buddy for Apple Silicon Macs running macOS 14 or later. Save ideas, links, images and files, keep them with projects, and turn useful captures into tasks. Storage, document text extraction, OCR and search run locally on your Mac.

**Current source candidate: 0.4.83 (139), under QA.** This source adds narrow note editing, transfer and recovery fixes; its build, installation and final qualification are pending. The last verified local installation remains build 138. [Current release notes](docs/RELEASE_NOTES_0.4.83.md) · [17 October QA campaign](docs/qa/full-app-qa-2026-10-17/REPORT.txt). DaBin is completely free, with no advertising or in-app purchases. The [App Store materials](docs/app-store/submission-pack-0.4.81-137-2026-10-16/README.txt) are frozen to build 137; downloadable releases and TestFlight require their own verified receipts.

## Capture, plan and organize

- **Projects** brings captures, files, tasks, task attachments and live project notes together. Choose **Manage projects…** below **New project…** in the project menu to rename, archive, restore, move all content, remove a project, or delete its contents into Recently Deleted. Archiving preserves unfinished drafts; it does not require clearing them first. Moving combines project notes while preserving destination content. Removing a project moves its content to Unfiled.
- **Tasks** keeps **Today**, **Upcoming** and **Completed** beside the current project or **All projects** dropdown. Common actions stay visible; optional planning details expand when needed. Planned work, deadlines and notification reminders remain separate. Original content, previews, attachments, checklists and unfinished edits survive task conversion and restart.
- **Captions** provides Daily and Weekly views, content filters and quick capture. Every card keeps its selection button visible at the **upper LEFT**, including files, images and tasks. Select one or many items for **Copy**, **Export ZIP**, **Archive** or **Delete**; Select all remains available. More actions sit above the full-width content. Image, PDF and screenshot previews keep the content visible; **Open original folder** reveals the saved file. Unsupported formats use a file fallback.
- **Project notes** support rich text, fonts and formatting, lists, links, find, undo/redo, pasted or dropped images/files, and an inline drawing made with a mouse or trackpad. Notes autosave locally and their cards preview formatting and embedded content. Export an editable RTFD document or save a visual PDF capture; Make task can reuse that copy. The document uses inline attachments rather than an unlimited spatial canvas.

Open a capture to view its content in a larger canvas. Native image/PDF/document previews support the available zoom, fit, page and pan controls. Large image views request bounded resolutions as the visible area changes. The current timing and visual qualification limits are recorded in the QA report.

**Captions, Day and Week always show the global search field**, before typing. Use it, **⌘K** or the configured global shortcut to find saved content; Back restores the calendar, selected dates and Quick Capture draft. Optional project, type, source and date filters refine results. Saved screenshots, image OCR, PDF text, supported plain text/RTF and Word `.docx` main-body text can be searched locally. Search does not scan every file on the Mac or send documents to an external AI service. [Search verification](docs/qa/permanent-timeline-search-2026-10-16/README.md), [format limits](docs/RELEASE_NOTES_0.4.20.md).

## The robot and Auto Capture

Launching or reopening DaBin opens its main window. **⌘⇧V** focuses the purple robot; click it or press Return to open DaBin. The manual robot remains available while Auto Capture is paused, including manual hover/paste/drop access. Pause continues to stop automatic clipboard/screenshot monitoring, recording feedback and automatic timer-alarm presentation. Running timer state is preserved for Resume.

Automatic **Clipboard** and **Screenshots** capture are independent opt-in choices, both off by default. Screenshots require a folder selected in the macOS picker. Choose a dedicated folder because new images there are treated as screenshots. Enabling a channel establishes a baseline rather than importing existing clipboard or folder contents. Pause/Resume controls the selected channels together. Quiet mode and macOS Reduce Motion limit decoration.

Source-app attribution and clipboard privacy markers are best effort. Manual website previews are optional and off by default; automatic links do not request them. The direct build's update checks are user initiated. These optional features can contact external hosts. Captures and backups have no separate app-level encryption, and another service may sync a folder you choose. [Privacy policy](native/Resources/PrivacyPolicy.md).

## Files, recovery and backups

Drag cards into other apps using native macOS content and verified outgoing file copies. The receiving application decides which formats it accepts. **Open original folder** locates DaBin's saved copy; importing, moving or removing a card keeps files at their original source locations.

Archive cards or projects to hide them without deleting their content. Deleted captures, task families and project contents go to **Recently Deleted**, with restore and supported Undo. Permanent deletion has its own confirmation. A `.dabinbackup` package includes metadata, originals, readable records, workspace notes and deleted captures; restore verifies it and adds missing content while rejecting conflicts. Device preferences and unfinished draft recovery are kept separately on this Mac.

**Rich notes require build 136 or newer.** Builds 135 and older do not preserve rich-note data when rewriting the workspace; downgrading after rich-note editing is unsupported. Create and verify a current-format backup before changing versions.

Settings groups appearance, robot/shortcuts, capture, local storage/search, privacy and update controls. Settings → Access → **Workspace zoom** locks the current app scale while keeping image/document preview zoom available. See the [native guide](native/README.md) for detailed flows, the [architecture](native/ARCHITECTURE.md) for code ownership and the [debugging guide](native/DEBUGGING.md) for operation traces and recovery boundaries.

## Current QA status

**Build 139 QA is in progress; not ready for App Store submission.** The [current campaign](docs/qa/full-app-qa-2026-10-17/REPORT.txt) retains baseline failures, expected regression failures and incomplete attempts separately. Final source-bound Direct/Store, native input, resource/timing, Sandbox, Xcode and local installation acceptance remains pending. Native keyboard acceptance requires an unlocked, logged-in session. The earlier locked-session failure remains recorded; focused native input/editor checks now pass in an unlocked session, while full window acceptance remains pending.

Historical build 137's final ten affected functional suites and fresh 887-check Search gate pass on their recorded source. Build 138's [workspace zoom setting checks](docs/qa/workspace-zoom-setting-2026-10-16/REPORT.txt) pass: four selected native suites (1,931 assertions), a fresh 887-check Search gate, verified local build/install and ten live Settings checks including restart persistence. These results do not qualify changed build 139 sources. Strict zoom timing, long-document first-search latency and native List reentrancy remain open, alongside distribution validation, reference-device acceptance, public policy parity and owner declarations.

The historical 16 October campaign covers the then-registered native Store Release suites, including real search typing/paste, tasks, notes, bulk actions, project management, recovery and stress. Its [report](docs/qa/app-store-readiness-2026-10-16/REPORT.txt) records completed scope, failures, source bindings and installation status. Interrupted runs and failed attempts remain evidence. Tests use fictional data; the personal archive is not a stress fixture.

The candidate avoids repeated normalization of each project note during multi-word search and skips unchanged native text-reader geometry callbacks. External rich text receives image metadata and aggregate attachment checks before native parsing; a rejected rich document remains recoverable and must not silently export a plain-text substitute. These changes require source-matched verification; they are not a claim of universal safety or zero crashes.

Reference-Mac/macOS 14, physical display/sleep and accessibility acceptance, controlled battery use, exact Apple-signed product validation, policy publication parity and owner/App Store Connect declarations are separate release gates. Strict zoom limits remain 50 ms input-to-layout and 33 ms runloop p95, using nearest-rank aggregation without deleting slow samples. See the report for current results.

The earlier [build 136 selected campaign](docs/qa/selection-notes-2026-10-16/REPORT.txt) and [15 October build 130 full campaign](docs/qa/full-local-qa-2026-10-15/REPORT.txt) retain their original scope and open limits. They do not certify the current candidate.

Eight build 137 [App Store screenshots](docs/app-store/submission-pack-0.4.81-137-2026-10-16/Screenshots/README.txt) use fictional projects, notes, tasks, images and PDFs. The frozen [submission pack](docs/app-store/submission-pack-0.4.81-137-2026-10-16/README.txt) includes listing/reviewer copy, icons, policy publication copy and owner-field checklist. Its source and signed-product parity must be reviewed for a newer candidate. A materials ZIP is not a signed uploadable app.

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

[Documentation index](docs/README.md) · [Changelog](CHANGELOG.md) · [Current QA campaign](docs/qa/full-app-qa-2026-10-17/REPORT.txt) · [Debugging guide](native/DEBUGGING.md) · [Build 138 feature QA](docs/qa/workspace-zoom-setting-2026-10-16/REPORT.txt) · [App Store checkpoint QA](docs/qa/app-store-readiness-2026-10-16/REPORT.txt) · [Historical quick guide](docs/DaBin-Quick-Guide.pdf).

The repository includes native source, resources, tests, release tools, design history and selected synthetic QA evidence. Generated apps, ZIPs, compiler caches, personal captures, private backup inventories and signing credentials stay local. Historical reports keep their original date/scope; the current QA index explains refreshed legacy-path fixture outputs. No open source license has been granted.
