# DaBin 0.4.75 (130) — local candidate and source sync

Published source/documentation status: 16 October 2026. Local QA and installation were verified on 15 October. This entry summarizes accepted changes since the repository's previous source snapshot, 0.4.43 (98); it is not a claim that every feature was introduced in build 130.

## App changes

- Preview-led capture, task and project cards preserve images, PDFs and screenshots when content becomes a task. Original-folder actions expose the saved local file; unsupported formats retain a file fallback.
- Captions put selection at the upper right and actions above the content, leaving the body full width. The project choice is available through its menu.
- Tasks uses a compact project selector with Today, Upcoming and Completed on the same row, while less common planning fields are optional.
- Manage projects is below New project in project menus. Rename, archive/restore, move all content, remove to Unfiled and delete into Recently Deleted preserve project/task families and source files. Project archiving preserves unfinished drafts without requiring the user to clear them.
- Card archive/delete controls, grouped selections and interrupted management/backup recovery use explicit transaction plans and durable recovery boundaries.
- Settings has clearer appearance, robot/capture, storage, search, privacy and update controls.
- The manual purple robot remains accessible while Auto Capture is paused. Command-Shift-V focuses it, and a click or Return opens DaBin. Automatic capture, saved-item feedback and timer-alarm presentation retain their pause boundaries.
- Bounded local search caches, visible-region image decoding, deferred archive work and zoom layout guards are retained. These changes do not clear the outstanding timing qualification below.

## Correctness fixes from the final campaign

1. Late website previews preserve both adopted and edited converted-task titles.
2. Retention protects recoverable capture/comment drafts and rechecks live protection after awaited work.
3. Retention shutdown prevents delayed cleanup from changing a stopped session.
4. Restore and batch Undo report current reminder failures without rolling back restored content or losing earlier errors; stale reminder outcomes are discarded.

Draft models now live in `CaptureDrafts.swift`. The architecture document, shared inventory, Xcode groups and regression coverage reflect those ownership boundaries.

## Validation and remaining work

The frozen comprehensive native run passed 135/138 suites. Two compile-only test fixture fixes passed on rerun with identical production/runtime resources, giving **137/138 combined**. Reconciled checks pass **112 Python tests, three Store suites, 31 sandbox checks, two Xcode smoke methods and eight real native picker cases**. Stress covers 1,000 records, 320 mixed operations, 25 restart comparisons, owned interruption checkpoints and all 12 app routes.

All 24 numeric resource gates pass on the diagnostic M5 Pro/48 GiB host. The 10,000-record fixture settles at 163.61 MiB RAM, 0.278% idle CPU of one core and 61.31 ms distinct-search p95. These do not certify minimum supported hardware or battery consumption.

The 600-second steady zoom gate still fails at 53.36 ms against 33 ms. A first long-document query takes 1.117 seconds. Existing AppKit warnings, initial PDF snapshot assertions, visible DOCX/RTF acceptance, real minimum-Mac/physical display/sleep/input testing, controlled battery runs and distribution signing remain open.

The local app and updater match the Release receipt and pass strict signature verification. All 701 pre-existing archive/preferences files match their verified backup through installation; capture preferences remain unchanged after launch. Robot focus/click and paused capture state were checked in the installed app. The private backup inventory is not published.

[QA report](qa/full-local-qa-2026-10-15/REPORT.txt), [structured results](qa/full-local-qa-2026-10-15/SUMMARY.json), [evidence index](qa/full-local-qa-2026-10-15/EVIDENCE_INDEX.json), [architecture](../native/ARCHITECTURE.md).

This is source publication and a locally verified ad-hoc-signed candidate. It does not create a binary release, resolve the open gates, upload to TestFlight or submit to Apple.
