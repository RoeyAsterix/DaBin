# DaBin 0.4.81 (137)

Current local App Store preparation candidate, 16 October 2026. DaBin is planned as completely free, without ads or in-app purchases. This page describes source behavior; the [current QA report](qa/app-store-readiness-2026-10-16/REPORT.txt) supplies exact test and installation status. No upload, distribution acceptance or Apple approval is implied.

## What changes

Rich-note import validates image metadata, paths and attachment references before native parsing. Images have bounded dimensions, depth, frame count and an aggregate decoded-pixel budget. File batches are checked against the retained selection and remaining document allowance before reading later files; an invalid batch leaves the editor unchanged. Repeated file references count toward the existing aggregate byte limits before parsing or serialization. Safe rich formatting and native image/file insertion remain available. Rejected saved rich bytes remain intact behind a read-only projection; a visual PDF/task copy must report rejection instead of quietly omitting embedded content. Editable RTFD export preserves the saved document.

Long multi-word project-note queries normalize each eligible note once per query. Text zoom ignores native geometry callbacks whose viewport is unchanged, avoiding a redundant complete layout while preserving reading position and selection. Strict performance fixtures use nearest-rank percentiles, retaining their original budgets and workload.

The Captions tab and logo now open with the permanent global search field, matching Day and Week. Typing into Quick Capture remains separate, and returning from Search preserves its draft and destination. Regression tests cover those actual navigation buttons, rapid typing and one Back/Forward pair at compact and expanded sizes.

The candidate retains upper-left card selection, bulk Copy/Export/Archive/Delete, draft-preserving project management, original-preserving previews/task conversion, and native rich project notes with images, files and drawing. Tasks offers Today, Upcoming and Completed; Week is capture history, not a separate task deadline calendar.

## Store preparation

The [submission pack](app-store/submission-pack-0.4.81-137-2026-10-16/README.txt) contains the English listing, reviewer guide, quick start, pricing decision, icons, current policy publication copy and eight reviewed native screenshots with fictional content. Screenshot/source provenance and owner/external gates are included. Historical PDF guides and screenshot sets remain historical.

## Compatibility and qualification

Apple Silicon, macOS 14 or later. Rich notes require build 136 or newer; older versions do not preserve rich fields when rewriting the workspace. Back up before changing versions; downgrade after rich editing is unsupported.

Local QA cannot establish all supported hardware, physical display/sleep or controlled battery behavior. Apple-signed package/runtime acceptance, policy publication parity, owner/Connect declarations and review remain separate. See the current report for failures and exact scope rather than inferring readiness from this preparation.
