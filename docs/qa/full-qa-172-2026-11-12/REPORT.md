# DaBin QA, stress and durability · 12 November 2026

DaBin 0.4.107 (173) is installed and running locally. This campaign exercised all 160 registered native Release suites, repaired the discovered Explorer restoration defect and verified the affected flows again. All 160 suites now have passing evidence across the initial sweep and correction runs. The original 154/160 baseline remains preserved. [Verification index](verification-index.json) · [Final installation](installed-173.json) · [Full baseline](direct-all.json)

## Repairs and follow-up results

| Finding | Resolution and verification |
| --- | --- |
| A remembered project selection could end up offscreen after native row heights settled. | Build 173 holds the selected item through the existing bounded viewport lifecycle. Back/Forward takes precedence, and user scroll, input, resizing or scope changes cancel protection. The complete window, Explorer keyboard, voice UI and viewport suites passed 1,102 checks. The original 600 ms guard and one-point gutter assertions passed. [Repair and exact patch](resources/viewport-trace/README.md) · [Independent review](independent-viewport-review.json) |
| Walkthrough test expected 12 steps. | The regression now asserts the exact current 14-step order. Software update and release-configuration checks pass. [Current-source configuration](config-173-final.json) · [Final documentation configuration](docs-config-final.json) |
| The long-title test required 398 points of text to fit simultaneously in a 325-point task viewport. | The corrected test checks complete text and both ends through the existing single page scroll. All 1,324 capture-detail navigation, fixed-action and draft checks passed. [Final affected suites](final-173-regressions.json) |
| Synthetic mouse moves never entered the Plus button's native tracking area. | The fixture now sends native entry/exit events, verifies delayed opening and cancellation, and checks that recording permissions and state stay unchanged. The complete 33-check voice UI suite passed. [Final native window suites](workspace-173-complete.json) |
| Preview and animation sampling exceeded budgets during concurrent Blender rendering. | Kept the 50 ms input and 33 ms zoom budgets. Paused rendering and repeated the checks, then verified the final build after rendering ended. Final preview input p95 was 26.62 ms and zoom p95 27.39 ms. Workspace input p95 was 19.84 ms and zoom p95 28.58 ms. Robot-close sampling also passed. [Final timing evidence](final-performance-173) · [Quiet replays](quiet-reruns.json) |
| Temporary media hosts launched an inherited-sandbox speech helper from an incompatible parent. | Corrected only the fictional renderer hosts with a status fixture. Their rerendered screenshots were byte-identical and new helper startup failures stopped. Five original fixture failures remain recorded. [Renderer correction](media/harness/verification.json) |

The shipping changes are confined to `ExplorerViewport.swift` and the build number. All other Swift views and artwork match the build-172 baseline. [Final source inventory](final-inputs.json) · [Media compatibility](media/capture-172-compatible-173.json)

## Stress, native flows and durability

The registry covers capture/import, immutable dates, Day/Week, scoped/global search, projects and management, notes, tasks and comments, timers/reminders, originals/previews, drag/export, Auto Capture, robot placement, voice captions, updates, recovery and window behavior.

Durability stress passed 8,586 assertions over 1,000 seeded records, 320 mixed operations, 25 restart comparisons, backup/restore and four real process-kill boundaries. Additional project-management, restore and window-draft suites exercised journal recovery and retry after termination. The 1,002-item native project fixture retained at most 29 materialized rows. Final cross-display testing passed 9,856 checks, including 24 native drags across mixed 1×/2× displays. All six final navigation, project, display and timing suites passed. [Final regression report](final-173-regressions.json)

Four real offline English transcription cases passed with the installed helper and existing pinned model cache in a network-denied sandbox. The app controller saved a fictional caption and reopened it in a second process with matching audio, transcript and timestamps. Project/global search passed. Build 173 contains the identical helper binary. [Voice and resource evidence](resources/README.md) · [Package verification](package-173.json)

Crash-report inspection found zero installed DaBin reports during the campaign and five earlier temporary media-helper startup reports. Diagnostic files can arrive asynchronously. [Scoped crash scan](resources/crash-report-scan.json)

## Installation, documentation and media

The installed executable, updater and speech helper match the final Direct Release receipt. Strict signature verification and reopening passed. Build 172 is preserved in the application's backup folder. A verified local test ZIP is available. [Installation](installed-173.json) · [Build receipt](direct-build-173.json) · [Local ZIP](../../../../../local-build-173/DaBin-0.4.107-173-macOS.zip)

Updated current-build statements, user instructions, debugging ownership, walkthrough links, changelog and canonical Store draft metadata. All 188 Python packaging, security, metadata and helper tests pass. The working Store draft targets 173. The last verified internal TestFlight delivery is 172. [Documentation audit](DOCUMENTATION.md) · [Canonical Python results](python/summary.json)

The local media packet contains ten 2560×1600 Mac screenshots, eleven feature images, all 14 walkthrough chapters at two widths, a two-page PDF, an animated web guide, three native preview videos and the refreshed one-minute Blender explainer with an editable packed scene and captions. Native captures use fictional build-172 data and are compatible with build 173's unchanged views. File decoding, format, source provenance and visual checks passed. Apple listing assets were not written during this campaign. [Media report](media/REPORT.md) · [Prepared materials](../../../../../store-submission-172/README.md) · [One-minute film](../../../../../store-submission-172/videos/DaBin-A-Clearer-Workday.mp4)

## Device scope

The newly installed build 173 averaged 0.497% of one CPU core during a 60.34-second sample after all QA/render workloads stopped. RSS peaked at 117.55 MiB and ended at 117.50 MiB, with zero retained growth during that sample. Window visibility and the existing user session were uncontrolled. [Raw build-173 sample](resources/installed-173-passive.json)

This host is an M5 Pro with 48 GiB on macOS 27.0.1, connected to AC and two displays. The M1 MacBook Air with 8 GiB/macOS 14 reference configuration is unavailable here. Battery discharge, physical sleep/wake, physical display hot-plug and live microphone/system-audio capture still require separate hardware qualification. Attached-display, simulated wake and interruption tests retain their stated scopes. [Resource measurements and budget definitions](resources/README.md)
