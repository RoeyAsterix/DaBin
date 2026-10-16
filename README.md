# DaBin

DaBin is a native desktop buddy for Apple Silicon Macs running macOS 14 or later. Save ideas, links, images and files, keep them with projects, and turn useful captures into tasks. Storage, document text extraction, OCR and search run locally on your Mac.

**Current source and verified local installation: 0.4.75 (130).** The local Release app is installed with matching executable/helper hashes, a prior-app rollback copy, verified archive preservation and working robot access. This source update does not publish a downloadable binary or upload a TestFlight build. [Release notes](docs/RELEASE_NOTES_0.4.75.md), [QA evidence](docs/qa/full-local-qa-2026-10-15/REPORT.txt).

## Capture, plan and organize

- **Projects** brings captures, files, tasks, task attachments and live project notes together. Choose **Manage projects…** below **New project…** in the project menu to rename, archive, restore, move all content, remove a project, or delete its contents into Recently Deleted. Archiving preserves unfinished drafts; it does not require clearing them first. Moving combines project notes while preserving destination content. Removing a project moves its content to Unfiled.
- **Tasks** keeps **Today**, **Upcoming** and **Completed** beside the current project or **All projects** dropdown. Common actions stay visible; optional planning details expand when needed. Planned work, deadlines and notification reminders remain separate. Original content, previews, attachments, checklists and unfinished edits survive task conversion and restart.
- **Captions** provides Daily and Weekly views, content filters and quick capture. Project choice is in the card menu, selection is at the upper right, and actions sit above the content. Image, PDF and screenshot previews keep the content visible; **Open original folder** reveals the saved file. Unsupported formats use a file fallback.

Open a capture to view its content in a larger canvas. Native image/PDF/document previews support the available zoom, fit, page and pan controls. Large image views request bounded resolutions as the visible area changes. The current timing and visual qualification limits are recorded in the QA report.

Use Search, **⌘K** or the configured global shortcut to find saved content. Optional project, type, source and date filters refine results. Saved screenshots, image OCR, PDF text, supported plain text/RTF and Word `.docx` main-body text can be searched locally. Search does not scan every file on the Mac or send documents to an external AI service. [Format limits](docs/RELEASE_NOTES_0.4.20.md).

## The robot and Auto Capture

Launching or reopening DaBin opens its main window. **⌘⇧V** focuses the purple robot; click it or press Return to open DaBin. The manual robot remains available while Auto Capture is paused, including manual hover/paste/drop access. Pause continues to stop automatic clipboard/screenshot monitoring, recording feedback and automatic timer-alarm presentation. Running timer state is preserved for Resume.

Automatic **Clipboard** and **Screenshots** capture are independent opt-in choices, both off by default. Screenshots require a folder selected in the macOS picker. Choose a dedicated folder because new images there are treated as screenshots. Enabling a channel establishes a baseline rather than importing existing clipboard or folder contents. Pause/Resume controls the selected channels together. Quiet mode and macOS Reduce Motion limit decoration.

Source-app attribution and clipboard privacy markers are best effort. Manual website previews are optional and off by default; automatic links do not request them. The direct build's update checks are user initiated. These optional features can contact external hosts. Captures and backups have no separate app-level encryption, and another service may sync a folder you choose. [Privacy policy](native/Resources/PrivacyPolicy.md).

## Files, recovery and backups

Drag cards into other apps using native macOS content and verified outgoing file copies. The receiving application decides which formats it accepts. **Open original folder** locates DaBin's saved copy; importing, moving or removing a card keeps files at their original source locations.

Archive cards or projects to hide them without deleting their content. Deleted captures, task families and project contents go to **Recently Deleted**, with restore and supported Undo. Permanent deletion has its own confirmation. A `.dabinbackup` package includes metadata, originals, readable records, workspace notes and deleted captures; restore verifies it and adds missing content while rejecting conflicts. Device preferences and unfinished draft recovery are kept separately on this Mac.

Settings groups appearance, robot/shortcuts, capture, local storage/search, privacy and update controls. See the [native guide](native/README.md) for detailed flows and the [architecture](native/ARCHITECTURE.md) for code ownership.

## Current QA status

The 15 October campaign passes **137/138 native suites** on identical production/resources: 135 from the frozen comprehensive run plus two corrected test-fixture reruns. Reconciled checks also pass **112 Python tests, three Store suites, 31 sandbox checks, two Xcode smoke methods and eight native picker cases**. Recovery tests cover interrupted saves, owned process kills, restarts, exact originals and all 12 app routes.

All 24 numeric resource gates pass on the measured M5 Pro with 48 GiB RAM. The 10,000-record fixture settled at 163.61 MiB footprint and 0.278% idle CPU of one core. These are diagnostic measurements on that host, not minimum-Mac acceptance or a battery-life guarantee.

**Open qualification:** the 600-second zoom steady timing is 53.36 ms against a 33 ms limit; first long-document search takes 1.117 seconds. Existing AppKit warnings remain. Initial PDF snapshot assertions fail despite a representative visibly correct native preview; visible DOCX/RTF checks remain unverified. Minimum supported hardware, physical sleep/wake and multiple displays, controlled battery use and distribution signing remain open. This is not a production or security certification.

[Full report](docs/qa/full-local-qa-2026-10-15/REPORT.txt) · [Structured results](docs/qa/full-local-qa-2026-10-15/SUMMARY.json) · [Published evidence index](docs/qa/full-local-qa-2026-10-15/EVIDENCE_INDEX.json) · [QA history](native/QA_RESULTS.md).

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

[Documentation index](docs/README.md) · [Changelog](CHANGELOG.md) · [Current release notes](docs/RELEASE_NOTES_0.4.75.md) · [Historical quick guide](docs/DaBin-Quick-Guide.pdf).

The repository includes native source, resources, tests, release tools, design history and selected synthetic QA evidence. Generated apps, ZIPs, compiler caches, personal captures, private backup inventories and signing credentials stay local. Historical reports keep their original date/scope; the current QA index explains refreshed legacy-path fixture outputs. No open source license has been granted.
