# DaBin documentation

**Current local build: 0.4.108 (282), 11 December 2026.** Project and file cards use compact wrapping icon actions, consistent type and aligned metadata. Meeting assistant keeps its robot recorder and comments visible; audio, language, agenda and context options open from the gear in a separate popover.

Context retrieval reads only the selected named project's saved archive. Transcription, embeddings and AI processing stay on the Mac. Apple Intelligence requires a supported Mac, macOS 26 or later and **Settings → AI Tools → Use Apple Intelligence**; it starts off unless you previously chose a setting. Turning it off cancels generation and rejects late results. Missing local models never trigger a cloud fallback.

Build 282 is a verified local/private testing build. This source and documentation update does not establish an App Store submission, TestFlight upload or new downloadable binary. Historical release packets retain their original build and qualification status.

[Mac guide](guide/index.html) · [Quick guide (PDF)](DaBin-Quick-Guide.pdf) · [reMarkable guide (PDF)](DaBin-reMarkable-Quick-Guide.pdf) · [Build 282 notes](RELEASE_NOTES_0.4.108_282.md)

**Get started with DaBin 0.4.108 (189).** Follow the robot in the workspace, or use the illustrated guide to try the same actions yourself. [Illustrated guide](guide/index.html) · [One-minute walkthrough](app-store/distribution-0.4.108-189/Guide/DaBin-walkthrough.mp4) · [Screenshot gallery and release materials](app-store/distribution-0.4.108-189/README.md).

**The local Bubble workspace includes compact captions, task cards and an updated capture menu.** [Screenshots, animation and local QA](qa/bubble-workspace-2026-11-14/REPORT.md).

**DaBin 0.4.108 (180) is available in internal TestFlight.** This build adds caption tabs, comments beneath previews, shelf pins and project filing shortcuts. The guided tour covers reMarkable notebook import. [Release verification](qa/testflight-180-final/README.md) · [Illustrated guide](guide/index.html) · [Store screenshots and videos](app-store/distribution-0.4.108-179/README.md).

**Build 176 introduced the recording control and workspace transition.** The robot carries its visible pose from the camera island into the opening workspace. The header distinguishes Auto Capture and voice recording by symbol, with a pause badge and a steady active indicator under Reduce Motion. [Watch the workspace open and close](qa/record-and-robot-2026-11-13/DaBin-island-round-trip.mp4) · [Build 176 verification record](qa/record-and-robot-2026-11-13/verification-index.json).

**Build 175 introduced cross-display dragging.** Drag the robot head to move DaBin between displays. The installed workspace completed a round trip between a VG27A monitor and the built-in Retina display. [Window test results](qa/window-drag-2026-11-13/drag-release.json) · [Installation and live checks](qa/window-drag-2026-11-13/installed-175.json).

**Build 174 introduced reMarkable notebooks.** One-way reMarkable notebooks are available in Settings → Storage. The approved companion connection has 51 imported notebooks and survives app replacement without duplicates. [Current feature report and limits](qa/remarkable-2026-11-12/REPORT.txt) · [Exact verification index](qa/remarkable-2026-11-12/verification-index.json) · [Installed app](qa/remarkable-2026-11-12/installed-174.json). [Internal TestFlight build 173](qa/submission-173-2026-11-12/release-status.json) and its pending App Store draft are unchanged. The full build-173 QA and frozen materials retain their [dated scope](qa/full-qa-172-2026-11-12/REPORT.md).

[reMarkable quick guide (PDF)](DaBin-reMarkable-Quick-Guide.pdf) · [Two-page guide](app-store/distribution-0.4.108-189/Guide/DaBin-Quick-Guide.pdf) · [Animated guide](guide/index.html).

Build 172 includes styled calendars, task comments, focus duration preserved through resizing, single-click project previews in extended windows, and configurable opening dimensions. See the [native guide](../native/README.md) for controls and the [release workflow](RELEASING.md) for build/export validation.

Speech-model setup is optional. You can record and play back voice captions without it. If you choose setup, Hugging Face sees your connection’s IP address and the model filenames requested; recordings, recording filenames, transcripts and speaker labels are not sent to that host. Transcription runs on your Mac, works offline after setup and has no cloud fallback. [Voice recording and model setup](guide/index.html#voice) · [Maintained guide source](guide/README.md).

The records below are historical checkpoints. Their current-source and installed-build statements describe those dated runs.

Historical build **0.4.101 (157)** repair covered native drag ownership, project keyboard selection, document magnification, zoom layout, long-text search, archive maintenance, image-region reuse and Notes controls. [Release notes](RELEASE_NOTES_0.4.101.md) · [Dated qualification](qa/repair-157-2026-11-03/REPORT.txt).

Historical baseline at the start of build 157 repair: local **0.4.100 (156), Direct/ad-hoc**; recorded TestFlight **0.4.97 (153)**. The [build 156 report](qa/full-qa-155-2026-11-03/REPORT.txt) retains its 146/149 Direct result, selected Store/sandbox/XCTest checks, installation and unresolved gates. Those historical receipts do not qualify changed source. The repair report owns current acceptance and delivery status.

Recent local updates: [task selection row, build 155](RELEASE_NOTES_0.4.99.md), [task sections, build 154](RELEASE_NOTES_0.4.98.md), [Show original, build 153](RELEASE_NOTES_0.4.97.md).

Previous verified local build: **0.4.96 (152)**. Recording skips DaBin’s own copies and native selections while preserving excluded-app protection during keyboard handoff. Seven selected Direct Release suites pass 1,991 assertions, including native Search. Final compilation, signatures, installed app/updater bytes and startup readiness pass; installed recording stayed paused. [Release notes](RELEASE_NOTES_0.4.96.md) · [Clipboard report, evidence and scope limits](qa/auto-capture-own-copy-2026-11-03/REPORT.txt).

Previous verified local build: **0.4.95 (151)**. [Release notes](RELEASE_NOTES_0.4.95.md) · [Central report](qa/task-redesign-2026-11-03/REPORT.txt) · [Native guide](../native/README.md) · [Debugging guide](../native/DEBUGGING.md). Saved tasks now have one scrolling page, fitted media with an explicit full-screen action, and expandable comments, reminders and planning below. Eleven targeted suites pass 7,462 assertions; thirteen current-source fictional-data visuals are reviewed. Corrected build, native Search, strict ad-hoc signature, installed-byte and read-only installed smoke checks pass. The report retains the initial installed candidate's crash and exact correction scope; historical receipts do not qualify changed sources. No Apple upload or public submission is implied.

Earlier November updates remain documented: [inline project management, build 150](RELEASE_NOTES_0.4.94.md), [Captions cleanup, build 149](RELEASE_NOTES_0.4.93.md), [task detail, build 148](RELEASE_NOTES_0.4.92.md), and [weekly/shared-header behavior, build 147](RELEASE_NOTES_0.4.91.md).

## Historical build 137 checkpoint — 16 October 2026

The following evidence, counts, installed-version statements and materials describe the frozen build 137 checkpoint. References to the latest source within this section mean that checkpoint's source, not the current candidate. The separate [build 138 workspace zoom verification](qa/workspace-zoom-setting-2026-10-16/REPORT.txt) remains historical as well.

The latest source adds permanent global Search to **Captions/Inbox reached through the Captions button or logo**, alongside the existing Day/Week fields, and keeps one Back/Forward pair. This narrow **one-production-file BoardView correction** has a clean **10/10 selected Store Release pass, 4,776 reported checks**, on core `eea421256b6a11562cad04b8e04b0362d5abc453adcd14a225c95e017db164e9` (dylib begins `2f064064`). It uses normal Foundation temp, no fixture adapter or keyboard bypass and no source changes. Independent reconciliation verifies all 170 current production/resource inputs and exactly the BoardView plus two-test delta from the pre-Inbox core. The initial 9/10 run is preserved; only its stale Header date-control expectation was corrected before all ten reran on unchanged production. Latest local delivery and visual evidence is complete within its separate scopes below. This is selected functional acceptance, not a final full 146-suite or distribution readiness claim.

The latest ten suites pass scoped Search (126), rich-note storage (55), Daily capture (212), Header interaction (2,704), task planning (389), tooltips (171), native Search (887), project browsing (75), card selection (93) and rich-note editing (64). Native Search exercises actual Captions/logo entry, same-editor rapid typing and exact matches, query/Back retention and Quick Capture draft/destination isolation; Header verifies the actual route's controls and compact geometry. These 4,776 assertions are not 4,776 independent user workflows.

Latest-source delivery checks are complete with frozen inputs: **31 enforced sandbox checks across two ad-hoc fixture processes**, unsigned Store Release build/preflight exit 0, **2/2 Xcode Release smoke methods**, and a direct Release build with a fresh **887-check native Search gate**. **0.4.81 (137) is installed locally**, with fingerprint `4bb3cc49…`, matching app/helper bytes and both strict signature checks exiting 0. Twenty sanitized checks in the actual installed app pass: permanent Captions/Day/Week/logo Search, typing/clear/Back/Command-K, Tasks tabs/project menu/card selection, paused capture and final responsiveness. All eight latest-source fictional-data screenshots are accepted, including the taller Capture composition with the permanent field fully visible. These are local unsigned/ad-hoc scopes; distribution validation, upload and Apple approval remain false.

The private archive tree was byte-identical through installation; managed-original bytes remain identical after live checks. The **whole archive tree is not byte-identical after launch/UI**: active database journals/shared memory and generated projections changed. No whole-tree or logical metadata-equality claim is made after those checks. No personal capture edit/save/delete/export or note-edit action was issued, and private archive content/fingerprints are not published.

All **17 targeted functional passes, strict timing values, resource/long-text/stress figures, 31-check sandbox and 933-check List diagnostic below describe the pre-Inbox-fix `ca2b…` baseline**, not acceptance for the latest header source. The earlier prior-core 144/146 qualification remains separate again. The pre-Inbox local Release 137 was built/installed and passed its fresh 597-check direct Search gate; live inspection then exposed the omitted Inbox entry path. Current receipts and limitations belong to the current QA report; new affected reruns must qualify the latest delta explicitly.

Source candidate at this checkpoint: **0.4.81 (137), 16 October 2026**. The installed local app at that checkpoint is **0.4.81 (137)**, direct-channel and locally ad-hoc signed, with final source/hash/signature and live checks. The [native guide](../native/README.md) describes behavior, including permanent Day/Week search, selectable preview-led cards, project management and rich project notes. The app is completely free, with no ads or in-app purchases.

The [current QA campaign](qa/app-store-readiness-2026-10-16/REPORT.txt) retains the prior frozen-core **144/146** qualification (138 full-run passes plus six test-only corrected default-temp reruns). After the exact two-source/two-test bounded-import correction, the pre-Inbox source has **17 unmodified targeted functional passes** across separate 7 + 10 default-Foundation-temp runs. The latter also retains a failed eleventh preview-performance suite. All 170 production/resource hashes matched that pre-Inbox snapshot. The full registry was not rerun on this changed core; these are not one clean final full-suite pass. **149 Python checks**, 57 offline performance-evidence controls and eight native adapter controls pass. Original failures and the broad run's copied-wrapper fixture scope remain preserved.

The completed pre-Inbox resource diagnostic passes **24 numeric host gates / 22 native receipts** at 5,000/10,000 records, but overall qualification remains **NOT_VERIFIED** on M5 Pro/48 GiB/macOS 26.6.2 rather than the minimum Mac or controlled battery. Pre-Inbox strict preview p95 **152.783/77.887 ms** fails 50/33 ms. The pre-Inbox uninstrumented 600-second workspace run passes input/layout **34.962 ms**, but steady zoom **49.554 ms** fails 33 ms; all 399 arrivals and 5,399 records survive. Timer intervals are preserved in aggregate/phase statistics, without persisted per-interval arrays, and save p95 **25.259 ms** is observational. Pre-Inbox model-only long-text first search is **1.07283 seconds**. Native List reentrancy remains open: a separate diagnostic completes 933 checks while reproducing 11 warnings and eight capped stacks, and does not count as unmodified functional or timing acceptance.

The pre-Inbox clean ad-hoc sandbox fixture passes **31 checks across two processes**; the original FinderInfo/FileProvider codesign failure before launch remains recorded. The pre-Inbox unsigned Store Release/preflight passes and Xcode Release smoke tests pass **2/2**, with frozen inputs. The post-Inbox Release 137, mandatory fresh 887-check Search gate and installed/live verification now pass. Exact distribution signing, installation/upgrade, minimum hardware/macOS, physical environment, battery, accessibility and owner submission declarations remain open; the candidate is **not ready for Store submission**.
The [historical build 137 App Store submission pack](app-store/submission-pack-0.4.81-137-2026-10-16/README.txt) contains English listing/reviewer copy, policy publication copy, icons and eight accepted latest-source fictional-data native screenshots with matching provenance. It is a draft materials pack, without a signed uploadable distribution binary. Final QA, signed-product parity, public policy parity and owner/Connect declarations remain open. [Store readiness](../native/APP_STORE_READINESS.md) distinguishes these gates from local testing; no upload or Apple approval is claimed.

- [Historical QA status and limits — 16 October](qa/app-store-readiness-2026-10-16/REPORT.txt)
- [Frozen build 137 App Store materials and checklist](app-store/submission-pack-0.4.81-137-2026-10-16/README.txt)
- [Current native app guide](../native/README.md)

## Historical user documentation and public downloads

Release notes, walkthroughs, PDF guides and earlier QA reports below preserve their dated build scope. Public download links follow published releases and do not identify source candidate 137 or a new TestFlight upload. The historical 15 October campaign combined 137/138 native-suite passes; it is not the result of the current campaign. [Historical report](qa/full-local-qa-2026-10-15/REPORT.txt), [results](qa/full-local-qa-2026-10-15/SUMMARY.json), [evidence index](qa/full-local-qa-2026-10-15/EVIDENCE_INDEX.json).

- [Historical DaBin 0.4.75 source and local QA](RELEASE_NOTES_0.4.75.md)
- [Latest in-app update package](https://github.com/RoeyAsterix/DaBin/releases/latest/download/DaBin-Latest-Update.zip) — for an existing DaBin installation
- [Latest unsigned Apple Silicon test package](https://github.com/RoeyAsterix/DaBin/releases/latest/download/DaBin-Latest-AppleSilicon.zip) — not a notarized public installer
- [DaBin 0.4.43 paused robot fix and upgrade validation](RELEASE_NOTES_0.4.43.md)
- [DaBin 0.4.7 local candidate notes](RELEASE_NOTES_0.4.7.md)
- [DaBin 0.4.8 performance candidate notes](RELEASE_NOTES_0.4.8.md)
- [DaBin 0.4.9 click-to-open candidate notes](RELEASE_NOTES_0.4.9.md)
- [DaBin 0.4.10 capture timestamps candidate notes](RELEASE_NOTES_0.4.10.md)
- [DaBin 0.4.11 robot consistency candidate notes](RELEASE_NOTES_0.4.11.md)
- [DaBin 0.4.12 tooltip restoration candidate notes](RELEASE_NOTES_0.4.12.md)
- [DaBin 0.4.13 capture-trail cleanup candidate notes](RELEASE_NOTES_0.4.13.md)
- [DaBin 0.4.14 robot closing candidate notes](RELEASE_NOTES_0.4.14.md)
- [DaBin 0.4.15 preview-led collection cards](RELEASE_NOTES_0.4.15.md)
- [DaBin 0.4.16 task timer alarm robot](RELEASE_NOTES_0.4.16.md)
- [DaBin 0.4.17 preview-led Explorer cards](RELEASE_NOTES_0.4.17.md)
- [DaBin 0.4.18 two-second UI messages](RELEASE_NOTES_0.4.18.md)
- [DaBin 0.4.19 smooth window corners and resize grips](RELEASE_NOTES_0.4.19.md)
- [Reviewed 0.4.6 candidate notes](RELEASE_NOTES_0.4.6.md)
- [Current Mac walkthrough](guide/index.html) · [Two-page PDF](app-store/distribution-0.4.108-189/Guide/DaBin-Quick-Guide.pdf)
- [Robot-led quick guide (historical PDF)](DaBin-Quick-Guide.pdf)
- [Friendly product and guide copy](DaBin-Friendly-Copy.txt)
- [Native app guide](../native/README.md)
- [DaBin 0.4.1 local candidate notes](RELEASE_NOTES_0.4.1.md)
- [DaBin 0.4.0 local candidate notes](RELEASE_NOTES_0.4.0.md)
- [59-second walkthrough archive (0.3.19 interface)](walkthrough/README.md)
- [DaBin 0.3.18 release notes](RELEASE_NOTES_0.3.18.md)
- [DaBin 0.3.17 release notes](RELEASE_NOTES_0.3.17.md)
- [DaBin 0.3.16 release notes](RELEASE_NOTES_0.3.16.md)
- [DaBin 0.3.15 release notes](RELEASE_NOTES_0.3.15.md)
- [DaBin 0.3.14 release notes](RELEASE_NOTES_0.3.14.md)
- [DaBin 0.3.13 release notes](RELEASE_NOTES_0.3.13.md)
- [DaBin 0.3.12 release notes](RELEASE_NOTES_0.3.12.md)
- [DaBin 0.3.11 release notes](RELEASE_NOTES_0.3.11.md)
- [DaBin 0.3.10 release notes](RELEASE_NOTES_0.3.10.md)
- [DaBin 0.3.9 release notes](RELEASE_NOTES_0.3.9.md)
- [DaBin 0.3.8 release notes](RELEASE_NOTES_0.3.8.md)
- [Privacy policy](../native/Resources/PrivacyPolicy.md)
- [App Store listing draft and screenshot history](app-store/APP_STORE_CONNECT_DRAFT.md)

## Product and design

- [Navigation and adaptive zoom handoff](NAVIGATION_AND_ZOOM_HANDOFF.md) — retained implementation; see [historical verification and limits](qa/full-qa-navigation-2026-10-04/README.md)
- [Product plan](../PRODUCT_PLAN.md)
- [Preview-first interface handoff — design reference](PREVIEW_FIRST_INTERFACE_HANDOFF.md)
- [Design specification — design reference](../design/DESIGN_SPEC.md)
- [Open Design handoff](../OPEN_DESIGN_HANDOFF.md)
- [Design prototype notes](../design/README.md)
- [Open Design redesign notes](../opendesign-redesign/README.md)

The prototype and handoff folders preserve the design process. Their older invisible-at-rest, no-menu-bar or separate-editor proposals are historical. The native app, [behavior contract](../native/CONTRACT.md) and [native app guide](../native/README.md) describe current behavior where design references differ.

## Engineering and release

- [Architecture](../native/ARCHITECTURE.md)
- [Behavior contract](../native/CONTRACT.md)
- [Implementation notes](../native/IMPLEMENTATION_NOTES.md)
- [Implementation plan](../native/IMPLEMENTATION_PLAN.md)
- [QA results](../native/QA_RESULTS.md)
- [Current build 157 repair and qualification status](qa/repair-157-2026-11-03/REPORT.txt)
- [Historical build 155/156 full QA campaign — 3 November 2026](qa/full-qa-155-2026-11-03/REPORT.txt)
- [Mac App Store readiness](../native/APP_STORE_READINESS.md)
- [App Store Connect draft](app-store/APP_STORE_CONNECT_DRAFT.md)
- [Historical build 137 App Store submission pack](app-store/submission-pack-0.4.81-137-2026-10-16/README.txt)
- [Historical build 98 selected Store suites and synthetic upgrade validation](qa/testflight-upgrade-0.4.43-98-2026-10-06/validation-summary.json)
- [Historical build 98 native test receipt](qa/testflight-upgrade-0.4.43-98-2026-10-06/native-qa-report.json)
- [Historical build 98 signing and upload status](qa/testflight-upgrade-0.4.43-98-2026-10-06/status.json)
- [Historical build 97 security/locality audit](qa/security-locality-2026-10-06/audit-report.json)
- [Historical build 86 TestFlight distribution status](qa/testflight-0.4.31-2026-10-04/status.json)
- [Historical 4 October full Release tests](qa/full-qa-navigation-2026-10-04/README.md)
- [Historical 4 October Store preparation](qa/app-store-preparation-2026-10-04/README.md)
- [Historical 24 September Store preparation](qa/app-store-preflight-2026-09-24/README.md)
- [Persistence QA notes](../native/Tests/PERSISTENCE_QA.md)
- [Release process](RELEASING.md)
