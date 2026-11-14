# DaBin full-flow QA — 8 November 2026

Status: **Local QA and delivery completed with open release qualifications.** The frozen baseline is **0.4.103 (159)**; corrected **0.4.104 (160)** is installed and running. This is a local engineering audit; no Git push, Apple upload or submission was performed.

## Scope and method

- Map all 65 current user-flow scenarios, including navigation, capture, recording, tasks, projects, rich notes, search, export, recovery, settings and companion behavior.
- Run all 150 registered native Release suites against frozen production inputs, retaining failures and exact input hashes.
- Run independent offline Python/build/metadata tests; investigate actual failures before editing.
- Verify changed behavior with focused regressions and finish with final-source qualification and local delivery when code fixes are needed.
- Exercise visual/native UI paths with fictional data. Destructive, failure-injection and bulk stress checks use isolated archives; the user's working records are not test fixtures.
- Keep physical input, multiple displays, sleep/wake, another Mac, minimum supported hardware, battery and Apple-distribution qualifications separate from native model/UI tests.

Baseline production build inventory: `fda0798836a356b83d0df6dc9a301ba18acc56a474ca68de0c19265f34d24816`. The full baseline report is `baseline-full/report.json`; prior results are background, not fresh passes.

## Baseline results

The complete frozen build-159 cohort finished at 18:38:24 UTC: **149 of 150 registered native suites passed**. All 150 ran, and `sourceChangedDuringRun` is false. The retained failure is `WorkspaceZoomPerformanceTests`; this is not an all-green result. [Machine-readable report](baseline-full/report.json), [per-flow evidence summary](baseline-results-summary.md).

| Area | Fresh baseline result | Practical scope |
| --- | --- | --- |
| Capture, import, original files, clipboard and Auto Capture | Passed relevant native suites | Isolated archives, private clipboard fixtures, own-copy suppression, source/destination rules and error paths. |
| Search and navigation | Passed relevant native suites | Native text entry/focus, day/week search, filters, excerpts, OCR/document indexing and history. |
| Tasks and comments | Passed relevant native suites | Creation/conversion, attachments, planning, reminders, focus timer, completion and comment persistence. Additional small-window pointer checks are recorded separately below. |
| Projects and rich notes | Passed relevant native suites | Management, drafts, moving/archiving, selection, notes, attachments and local persistence. |
| Copy, export, archive, deletion and recovery | Passed relevant native suites | Original-byte preservation, process-boundary transfers and interruption/failure-injection recovery. Native physical drops remain a distinct test. |
| Companion, settings, zoom and windows | Functional suites passed | Island/corner placement, opening/closing, preview reader, settings and gesture ownership. Workspace timing failed independently. |
| Two displays | Passed: 24 own-handler moves, 9,317 checks | Actual VG27A 1× and built-in Retina 2× screens; paused/active sign, header/chrome, drafts, selection and backing scale. Events invoke the fixture's own native handlers; this is not a physical pointer or disconnect/reconnect qualification. |
| Offline build/metadata tools | 158/161 Python test methods passed | Three metadata cases fail because the listing draft still targets 0.4.101 (157). |
| Static packaging | 29/30 checks passed | Generated Xcode inventory lacks the existing task-comment test file reference; production source inventory is intact. |

The 30-second workspace workload used 5,000 mixed records, five zoom cycles, 160 inputs, a 100-item durable burst and later arrivals. Input-to-layout p95 was **31.617 ms** (50 ms limit, pass); steady-zoom run-loop p95 was **35.942 ms** (33 ms limit, fail). Native resize p95 was 16.916 ms, included within scheduling wait rather than additive to it. RSS increased from approximately 231 to 246 MiB while the archive grew; this is not a leak diagnosis or a battery measurement. The separate preview-reading workload passed at **32.469 ms** active-zoom p95 and **31.213 ms** input-to-layout p95. Original timing failures are retained; instrumentation cannot qualify a release.

Host: Apple M5 Pro, 48 GiB RAM, macOS 27.0.1. Results do not certify the oldest supported Mac or macOS 14.

## Follow-up investigations

- Small-window comment controls: both the 480 × 570 Extended fixture and 400 × 460 task fixture successfully scrolled to and clicked Post, saved exactly one reply, cleared its draft and retained unrelated metadata. Extended passed 41 checks; the navigation cohort passed 1,288 after a test-only unused-result compiler correction. No comment-layout production fix was justified by a cropped screenshot alone. [Visual and narrow-window evidence](visual-audit.md).
- Robot appearance: independent native-window captures, layer-state inspection and PNG pixel/hash comparisons did not establish a missing dark-mode robot. Tool-rendered image appearances were inconsistent despite identical source PNG bytes; the earlier cache-display-causality hypothesis is retracted. No robot production change is justified by this observation.
- Explorer insertion anchoring: the corrected fixture reproduced reading-position loss through a **383→400→383-point** native gutter transition with unchanged outer window and scroll-view size. Resize and user-scroll controls passed. The previous guard discarded the anchor on any clip-width change. The correction compares outer scroll-view/window size and clip height, preserving width-only gutter reflow while retaining real resize/input cancellation. Final validation **passes**: the forced round trip completes in 392 ms, the exact original capture survives, and its offset returns from 81 to **81 points** after expiry. Resize and user-scroll controls also pass. The strengthened complete workspace suite passes **967 checks**. Earlier fixture-admission mistakes remain retained separately. [Red regression](explorer-scroller-corrected/workspace_window_qa_output/explorer-scroller-regression.json), [final forced round trip](final-gutter-roundtrip/workspace_window_qa_output/explorer-gutter-roundtrip.json), [final reading-position receipts](final-gutter-roundtrip/workspace_window_qa_output/explorer-scroller-regression.json).
- Workspace zoom: bounded timestamp and stack profiling found exactly one native frame change for each changing input, with substantial native focus-loop and row-layout work inside `setFrame`. It did not establish a safe small optimization; the 33 ms gate remains open. Instrumentation was removed, and the canonical performance test matches the build-159 baseline byte for byte. [Diagnostic analysis](zoom-trace-2/diagnostic-analysis.json).
- Compiler isolation: the nested pending-frame helper is now explicitly main-actor isolated before mutating AppKit layout state. Its existing callers already execute on that actor. Fresh Direct and Store production-module compilation passes, as do coalescing/cancellation, preview ownership and layout regressions.
- Offline maintenance: current metadata now matches 0.4.104 (160), with the old local 157 draft retained separately; the generated project includes the existing task-comment test. **161/161 Python methods, 30/30 static packaging checks and 13/13 local draft metadata checks pass.** This does not update or verify Apple's external listing. [Final tooling evidence](tooling-final/SUMMARY.txt).
- Native drag: the user reported all four physical transfers successful, without matching helper drop receipts. At the user's request, the agent subsequently performed all four GUI attempts, reran the current 81-check native and 46-check cross-process suites (both passed), and compared the failure with a plain AppKit drag source. The control also failed to drop: recorded system pointer/button state did not follow synthetic window events, and neither path reached the receiver. This supports an automation/activation limitation, not a confirmed DaBin defect. No further manual repetition is requested, and physical drop qualification remains separate. All retained failures and diagnostic scope are in the [drag self-check](drag-selfcheck.md).

## Final candidate verification

Production build inventory for **0.4.104 (160)**: `00076d167801ddbcf6051806861c92e1bb9313e20453b846c2467dd86361237a`. The production Swift delta from build 159 is limited to `ExplorerViewport.swift` and the actor annotation in `WorkspaceZoom.swift`; no feature or keyboard control was removed.

| Final-source check | Result | Evidence |
| --- | --- | --- |
| Navigation-history model | 123 checks passed | [Report](final-navigation-model/report.json) |
| Affected native integration | 11/11 suites passed, inputs unchanged | [Report](final-affected-2/report.json) |
| Exact gutter round trip | 967 workspace checks passed, including forced 383→400→383 and both release controls | [Report](final-gutter-roundtrip/report.json) |
| Mandatory fresh Search input gate | 1,585 checks passed, inputs unchanged | [Report](search-build-gate.json) |
| Offline tools/static inventory | 161/161 Python methods; 30/30 static checks | [Summary](tooling-final/SUMMARY.txt) |
| Actual Xcode Store Release build | Passed unsigned compile and packaging, inputs unchanged | [Receipt](../../../native/build/store-full-flow-160/store-candidate-receipt.json) |
| Store updater/configuration | 2/2 headless suites, 59 checks passed | [Store summary](store-channel-160-summary.md) |
| Enforced sandbox fixture | 31 save/reopen/search/export checks passed, including denied external read/write | [Store summary](store-channel-160-summary.md) |
| Local Release build and installation | Passed; 0.4.104 (160) installed, strict signature verification and both executable hashes match | [Build receipt](local-build-receipt.json), [installed verification](installed-verification.json) |
| Installed-app smoke | Passed: Projects/Tasks/Captions navigation, actual search entry and zero-match response, query cleared; Auto Capture remains paused | [Smoke receipt](installed-smoke.json), [running process](installed-process.json) |
| Follow-up native/cross-process drag regressions | 2/2 suites passed, 127 checks; inputs unchanged; GUI drops remain unqualified | [Drag self-check](drag-selfcheck.md), [regression report](drag-160-native-regression/report.json) |

These are separately scoped cohorts. The original complete 150-suite run belongs to build 159; this report does **not** claim a fresh all-green 150-suite build-160 run. The later workspace repeat strengthens and supersedes that suite's earlier 965-check regression result; repeated assertions are not added to inflate a distinct test count. Store sandbox evidence uses an isolated, ad-hoc-signed fixture with fictional data, not the Apple-distribution-signed app.

## Local delivery

The installed app is `/Users/roeylibfeld/Applications/DaBin.app`. The previous build is preserved at `/Users/roeylibfeld/Applications/.DaBinBackups/20261108-212611-c69af9b5.app`. The installer did not modify the archive, and the installed-app smoke did not edit records or enable Auto Capture.

A strict verification of the generated app in Documents initially failed because FileProvider added FinderInfo metadata to the nested updater bundle. A metadata-free copy using the existing installer routine passed strict verification with unchanged executable bytes; the final installed app also passed. This is explicitly retained as a packaging-environment failure, not silently omitted. [Original verification](local-candidate-verification.json), [clean-copy verification](local-clean-copy-verification.json), [install log](local-install.log).

An exact native source snapshot is preserved at `/Users/roeylibfeld/Documents/ChatGPT/DaBin/full-flow-160-2026-11-08/source/native`. All 205 production inventory entries match the installed build; the snapshot contains 456 source, test, configuration and documentation files, excluding generated builds/caches and user settings. `LOCAL_APP_SOURCE.txt` points to build 160 and its previous contents are preserved. [Snapshot verification](source-snapshot-verification.json).

A passive 60-second observation of the installed app, with the workspace visible and Auto Capture paused, measured **0.55% of one CPU core** on average and RSS between **176.56 and 176.61 MiB**. No app interaction was performed during the interval. This is a single-host observation, not a controlled thermal, battery, wakeup, minimum-Mac or long-duration budget qualification. [Raw samples and scope](installed-idle-observation.json).

## Remaining release qualifications

- **Workspace zoom timing remains open:** 35.942 ms exceeds the unchanged 33 ms active run-loop p95 limit. No threshold was relaxed and no speculative focus-control rewrite was shipped. This campaign ran the normal 30-second workload, not the separate ten-minute release soak.
- **Native table warnings remain unresolved:** the full baseline logged 29 table-reentrancy warnings and one protected range truncation (`{0, 1006}` against 296). The fresh passing Search gate logs 15 reentrancy warnings. The 11 final affected suites and final gutter repeat contain none of the scanned warning patterns, but that does not clear the other paths. Earlier standalone SwiftUI diagnostics reproduced reentrancy; sole product/framework attribution is not established. [Bounded runtime-log scan](runtime-log-scan.json), [stability review](stability-audit.md).
- **Physical drop confirmation is not corroborated by this helper receipt.** The user's successful report remains separate. The later agent-run four-sample attempt and plain AppKit comparison expose a shared simulation/activation limitation; they do not qualify external Finder/browser/sandbox-destination mouse drops. Current native and cross-process regressions pass. [Follow-up evidence](drag-selfcheck.md).
- Another Mac, the lowest supported hardware/macOS, physical sleep/wake and display disconnect/reconnect, controlled idle/battery budgets, and Apple-signed upgrade/distribution are not qualified here. Actual two-display own-handler movement is qualified as described above.
- No Apple upload, public submission or Git push was performed. Local metadata/static checks do not establish external listing readiness or approval.

The flow map distinguishes source-reviewed scenarios from tested behavior. The remaining qualifications above prevent an unconditional production-release or “bug-free” certification.

## Suggested flow improvements

These proposals are separate from bug fixes and have not been implemented in this QA pass. Keep the existing functions and static header.

| Priority | Improvement | Why it helps |
| --- | --- | --- |
| 1 | Add a dedicated Tasks Week view with clear deadline/planned-date semantics. | Captions Week is a receipt timeline and cannot answer “what is due this week?” reliably. |
| 2 | Rename Notes’ “Save note” action to “Save PDF capture.” | The notebook already autosaves; the action creates a separate capture, which the current wording obscures. |
| 3 | Make reversible card archiving preserve unfinished drafts as consistently as project archiving. | Users should not have to guess which editor prevents an archive action. Keep recovery safeguards. |
| 4 | Label planned dates, deadlines and reminders by role. | A task can legitimately appear in Today and Upcoming for different reasons; the reason should be visible. |
| 5 | State export format and scope directly in action titles. | Day/Week text, selection ZIP, complete project Shelf and archive backup include different content. |
| 6 | Explain snippet aliases and Shelf membership briefly, especially when removing them. | Removing a shortcut or membership should be clearly distinct from deleting the saved item. |
| 7 | Explain Auto Capture’s active sources and destination on first use. | “Record” can suggest video/audio recording; DaBin instead monitors selected clipboard/folder sources. |
| 8 | Offer a denser scan layout for mixed project cards. | Wide rows inherit the tallest image card’s height, leaving large gaps below shorter notes. Preserve previews and upper-left selection. |

The [flow audit](flow-map-audit.md) provides source evidence and proposed acceptance criteria for the first seven improvements. Suggested usability metrics are future test targets, not measured results. It also identifies three focused maintainability opportunities: a typed task-view scope, an explicit management-admission policy, and clearer separation of reader integration fixtures from passive-preview fixtures.
