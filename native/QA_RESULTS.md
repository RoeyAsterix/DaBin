# DaBin QA results

## Latest task destination update — 0.4.108 (248), 3 December 2026

**Build 248 is installed and running locally.** New tasks inherit the current project; the task dropdown now offers the searchable project chooser and Unfiled. Explicit choices remain with the draft through navigation and restart, including before typing. Four targeted suites passed on unchanged production code (1,500 checks), followed by the mandatory 1,873-check Search build gate. Three fixture images and the installed chooser were reviewed. The [targeted report](../../../output/qa/task-project-default-248-2026-12-03/REPORT.md) retains the initial test-fixture failure, correction, build identity and exact scope. The user's existing draft was left open and untouched after approval review blocked navigation away from it. Earlier full-platform release gates remain open; no Apple upload is implied.

## Latest local presentation update — 0.4.108 (247), 3 December 2026

**Build 247 is installed and running locally.** Project lobby cards show the entered title, file name or task name above the preview, beside the upper-left selection control. Both targeted card/Orbit suites passed, eight native fixture renders were reviewed, and the final Release build passed its 1,873-check Search gate. Installed hashes match the build receipt; native navigation to Projects and card title controls were verified. The [targeted report](../../../output/qa/project-lobby-titles-247-2026-12-03/REPORT.md) owns this result. The previous full-platform timing and qualification limits below remain open; no Apple upload is implied.

## Most recent full-platform QA — 0.4.108 (246), 3 December 2026

**Build 246 is installed and running locally, with open release gates.** The [full report](../../../output/qa/full-platform-245-2026-12-03/REPORT.md) owns the source identities, retained failures, corrections and delivery evidence. The complete 190-suite campaign passed 188; AI import cancellation/retry was corrected and the final affected cohort passed 14/14 with unchanged inputs. The final build also passed its 1,873-check native Search gate. Tooling passed 293 tests, and complete strict-concurrency main-app typechecking passed with zero warnings/errors. These separate cohorts are not an all-190 final-source pass claim.

Corrections cover recovery-file ownership, bounded metadata reads/writes, AI cancellation compensation, submenu Back hit areas, project labels on task destinations, repeated normalization allocations and duplicate Shelf/Clipboard render queries. Actual local transcription passed fictional one-/two-speaker and silence cases, plus a network-denied App Sandbox host; packaged-helper resource observation remains unverified.

Final-source 5,000/10,000-item fixtures passed every measured numeric launch/search/memory/idle-CPU budget on this M5 Pro. The 10,000-item run measured 66.52 ms cold search, 158.42 MiB settled footprint and 0.53% of one CPU core idle. **Whole-workspace zoom still fails the unchanged 50/33 ms timing gates** (full01: 440.95/107.56 ms); unsuccessful layout experiments were reverted. Minimum hardware, battery and physical multi-display coverage remain unverified. The unsigned Store build was stopped before compilation after Xcode stalled in macOS file coordination; no distribution qualification is implied.

Strict local app verification and installed hashes match the build receipt. Trusted native UI checks verified typed search across tabs, retained Week selection/all-dates search, seven date controls, Week-to-Day navigation and task/voice/Auto Capture options. The test query was cleared, Projects restored and Auto Capture left paused. Existing archive data and the previous app bundle were preserved. See the report for live-session resource observations, warning limits and UX follow-ups.

## Historical full-flow QA — 0.4.104 (160), 8 November 2026

The [full-flow report](../docs/qa/full-flow-2026-11-08/REPORT.md) owns this campaign's exact evidence and local delivery. The frozen build-159 baseline completed **149/150 native suites**, including the actual attached 1×/2× display fixture. Workspace zoom's **35.942 ms** active run-loop p95 misses the unchanged **33 ms** gate; input-to-layout passes its separate 50 ms limit. This failure is retained.

Build 160 corrects reproduced reading-position loss through a transient native scrollbar gutter and explicitly isolates pending AppKit layout requests to the main actor. Narrow-window comment posting passes its new native checks. Offline tooling passes **161/161 Python methods** and **30/30 static checks** after metadata/inventory correction. Final validation passed 11/11 affected integration suites, the strengthened 967-check workspace regression, the 1,585-check Search build gate, unsigned Store packaging and an isolated 31-check sandbox fixture. **Build 160 is installed and running locally**, with matching executable hashes, strict signatures and a passing installed navigation/search smoke. These separately scoped results are not combined into a clean full build-160 suite claim. Zoom timing, retained native table warnings and unperformed physical/reference-hardware qualifications remain open. Historical results below retain their original scope.

## Historical repair candidate — 0.4.101 (157), 3 November 2026

The [repair report](../docs/qa/repair-157-2026-11-03/REPORT.txt) owns current source-bound results, retained failures and actual delivery. Validation is in progress; no clean final 149-suite acceptance, build 157 installation or Apple upload is established here. The unchanged timing limits, current native keyboard/drag regressions, final media verification, thermal-valid resources, Store/package/runtime and hardware gates remain required. Do not combine passing suites from different repair snapshots into a clean full-run claim.

Historical baseline at the start of build 157 repair: local **0.4.100 (156), Direct/ad-hoc** and recorded TestFlight **0.4.97 (153)**. Their evidence below remains historical. Later outcomes belong in the repair report so this guarded documentation can remain frozen during final validation.


## Historical full QA — 0.4.100 (156), 3 November 2026

**Testing and local delivery completed with open release gates.** The final unchanged-source Direct Release run passed **146/149 suites**. NativeContentDrag remains intermittent (three predeclared repeats: pass/fail/pass); preview and workspace runloop p95 exceed the unchanged 33 ms budget. The 600-second supplement also fails that timing gate. Native logs retain 14 reentrancy warnings, one range truncation and 65 unattributed sandbox-extension denials. The bounded crash-report scan found no matching final-run event; it is not a universal no-crash guarantee.

Selected Store Release passed **12/12 suites**, with separate 31-check ad-hoc sandbox smoke, unsigned packaging/preflight and **2/2 actual XCTest cases**. Offline tooling covers **153 distinct tests**: 135 unaffected prior tests plus 18 metadata tests revalidated after final documentation changes. Direct and Store README-dependent UpdateConfiguration reruns each passed 42 checks with the final README unchanged; these separate repeats do not inflate the distinct count. Five-thousand-record numeric targets passed on this host, but startup drain remains substantial; all 10k numeric acceptance evidence is invalid because thermal state became fair. PDF initial Fit and DOCX text visibility remain open. Twenty-nine representative native PNGs and 33 large-media PNGs have separately scoped visual reviews.

**Local Direct ARM64 Release 0.4.100 (156) is installed and verified**, with fresh mandatory SearchInput 1,544 checks, strict ad-hoc app/helper signatures, matching executables and expected running path. Read-only installed observations retain global search, card selectors and the intended absence of the idle Tasks count/Select all row; recording stayed paused. A 60.347-second passive sample observed 0.481% of one CPU core and at most 124.953 MiB RSS, without controlled idle, GPU/footprint or battery qualification.

The [central report](../docs/qa/full-qa-155-2026-11-03/REPORT.txt) and its acceptance table own exact evidence and limits; overall release acceptance remains false. Build 153 is the last documented internal TestFlight version. No Apple upload or public submission was performed. Initial build 155's **145/149** baseline and the intentionally interrupted first build 156 run (**96 passed**) remain historical, not replacement final results.

## Historical local update — 0.4.97 (153), 3 November 2026

The caption **Show original** shortcut passes **five targeted Direct Release suites, 3,464 assertions**, including the fresh native Search gate. Three fictional-data renders confirm narrow/wide placement and the retained task layout. Clean Release compilation, strict signatures and installed app/updater hashes pass. Native inspection of the installed app confirms Copy, Show original and More on an image caption, with Save changes disabled and recording still paused. The action was not invoked on personal content. The [caption-action report](../docs/qa/caption-show-original-2026-11-03/REPORT.txt) retains exact receipts, the corrected initial test-fixture failures and the unverified physical second-display Search scenario. No Apple distribution update is implied.

## Historical verified checkpoint — 0.4.96 (152), 3 November 2026

The clipboard recording fix passes **six targeted Direct Release suites, 447 assertions**, in final-source cohort qa-4 after explicit MainActor isolation of its clipboard-interaction closure. The [clipboard report](../docs/qa/auto-capture-own-copy-2026-11-03/REPORT.txt) records source identity, all six suite counts and copied evidence. All 188 recorded inputs match after the run, which reports `sourceChangedDuringRun=false`. Tests cover native text selection on private pasteboards, DaBin-origin markers, native file/image/rich representations, immediate keyboard handoff, excluded sources and intentional manual Paste. Native PDF selection and physical keyboard input are outside this targeted scope.

The fresh canonical Search gate passes **1,544 assertions**, bringing final-source acceptance to **seven unique suites and 1,991 assertions**. All 182 recorded production/resource/runner inputs match qa-4 exactly, and both cohorts report unchanged inputs during execution. The final Search log leaves physical second-display clicking **NOT VERIFIED** because only one display is attached.

The earlier qa-3 and first Search gate also passed on their own preceding source. The first canonical build then emitted actor-isolation warnings and was not installed. Those receipts remain under `pre-correction` and are not counted again.

The initial qa-1/qa-2 attempts retain their failed native-selection fixture and its standalone AppKit diagnostic. The correction uses the editor’s advertised native writable types; no production change was needed for that fixture failure. **0.4.96 (152) is installed and verified.** Final compilation has no compiler warnings or errors; strict local signatures and installed app/updater bytes match the build receipt. Startup inspection confirms enabled controls, Search and the preserved paused recording state. The installed app was not used for a live recording test; the private-board regressions own that scope. No TestFlight or public App Store update is implied.

## Historical verified checkpoint — 0.4.95 (151), 3 November 2026

The saved-task redesign and follow-up correction pass **eleven unique targeted Direct Release suites, 7,462 aggregate assertions**, reconciled from native8 and native11. The [central task-redesign report](../docs/qa/task-redesign-2026-11-03/REPORT.txt) binds the exact accepted scope. All 172 current production sources, six recorded resources and three runner scripts match both cohorts; every accepted test matches its own passing hash, and both cohorts report `sourceChangedDuringRun=false`. The only changed common input is the new accessibility test harness. Repeated DetailPreview checks are counted once.

Coverage includes native Search typing, task state and planning, generated filename presentation, fitted media and full-screen reader lifecycle, compact/wide detail controls, draft/scroll restoration, card actions and comment deletion/Undo. The accessibility suite adds image/PDF follow-ups, disclosure actions, original-byte preservation and explicit reminder completion without task conversion. Its default mode uses **MainActor own-process AX API reads and native NSObject press actions**; it does not establish a separate trusted external client's behavior.

**Corrected 0.4.95 (151) is installed and verified.** The canonical Release build passes warnings-as-errors compilation and a fresh 1,544-check native Search gate. Installed app/helper hashes match the build receipt and strict ad-hoc signatures pass. Trusted CUA navigation opens the previously crashing Tasks image, enters full screen and returns with Escape; its saved reminder stays unchanged and full external AX remains responsive. No edit, completion, save, copy, original-file opening or deletion action was performed. Thirteen current-source fictional-data visuals are accepted. These separate build, visual and smoke checks do not inflate the 7,462 targeted assertion total.

A separate trusted CUA smoke check also passes on a current-source 400px fictional image fixture: Tasks detail, full-screen open/return, Comments expansion and the separate Captions detail survive full external AX traversal. Comments returned an AX failure status even though the screenshot and hierarchy confirmed the action; this is retained in the external-smoke receipt. This manual fixture smoke is separate from installed-app verification and adds no automated assertion count.

The initial installed build-151 candidate crashed during an external accessibility hierarchy read. Its pre-smoke native6/native7 and build/install receipts are preserved separately. Native8/9/10 accessibility-harness failures remain retained and excluded from the accepted results; native11 passes both requested suites after test-only corrections. These targeted results do not reopen historical minimum-Mac, battery, physical-display, signing or Apple-distribution gates, and no public or TestFlight update is claimed here.

## Historical checkpoint — 0.4.91 (147)

The [central report](../docs/qa/weekly-header-2026-11-02/REPORT.txt) records final source identity, actual tests, retained failures, installed version and open gates. Use that report for build 147 qualification and delivery status; no earlier results qualify the changed Week or header implementation. The last verified internal beta is 0.4.90 (146), available in Personal Testing, as recorded in the [internal handoff](../docs/qa/internal-testing-2026-11-02/READINESS.txt). The following checkpoint keeps its original source/receipt scope.

## Historical checkpoint — 0.4.81 (137), 16 October 2026

The latest source adds permanent global Search to **Captions/Inbox reached through the Captions button or logo**, alongside the existing Day/Week fields, and keeps one Back/Forward pair. This narrow **one-production-file BoardView correction** has a clean **10/10 selected Store Release pass, 4,776 reported checks**, on core `eea421256b6a11562cad04b8e04b0362d5abc453adcd14a225c95e017db164e9` (dylib begins `2f064064`). It uses normal Foundation temp, no fixture adapter or keyboard bypass and no source changes. Independent reconciliation verifies all 170 current production/resource inputs and exactly the BoardView plus two-test delta from the pre-Inbox core. The initial 9/10 run is preserved; only its stale Header date-control expectation was corrected before all ten reran on unchanged production. Latest local delivery and visual evidence is complete within its separate scopes below. This is selected functional acceptance, not a final full 146-suite or distribution readiness claim.

The latest ten suites pass scoped Search (126), rich-note storage (55), Daily capture (212), Header interaction (2,704), task planning (389), tooltips (171), native Search (887), project browsing (75), card selection (93) and rich-note editing (64). Native Search exercises actual Captions/logo entry, same-editor rapid typing and exact matches, query/Back retention and Quick Capture draft/destination isolation; Header verifies the actual route's controls and compact geometry. These 4,776 assertions are not 4,776 independent user workflows.

Latest-source delivery checks are complete with frozen inputs: **31 enforced sandbox checks across two ad-hoc fixture processes**, unsigned Store Release build/preflight exit 0, **2/2 Xcode Release smoke methods**, and a direct Release build with a fresh **887-check native Search gate**. **0.4.81 (137) is installed locally**, with fingerprint `4bb3cc49…`, matching app/helper bytes and both strict signature checks exiting 0. Twenty sanitized checks in the actual installed app pass: permanent Captions/Day/Week/logo Search, typing/clear/Back/Command-K, Tasks tabs/project menu/card selection, paused capture and final responsiveness. All eight latest-source fictional-data screenshots are accepted, including the taller Capture composition with the permanent field fully visible. These are local unsigned/ad-hoc scopes; distribution validation, upload and Apple approval remain false.

The private archive tree was byte-identical through installation; managed-original bytes remain identical after live checks. The **whole archive tree is not byte-identical after launch/UI**: active database journals/shared memory and generated projections changed. No whole-tree or logical metadata-equality claim is made after those checks. No personal capture edit/save/delete/export or note-edit action was issued, and private archive content/fingerprints are not published.

All **17 targeted functional passes, strict timing values, resource/long-text/stress figures, 31-check sandbox and 933-check List diagnostic below describe the pre-Inbox-fix `ca2b…` baseline**, not acceptance for the latest header source. The earlier prior-core 144/146 qualification remains separate again. The pre-Inbox local Release 137 was built/installed and passed its fresh 597-check direct Search gate; live inspection then exposed the omitted Inbox entry path. Current receipts and limitations belong to the current QA report; new affected reruns must qualify the latest delta explicitly.

**Not ready for Store submission: prior frozen core 144/146; pre-Inbox source 17 targeted unmodified functional passes; latest Inbox correction 10/10 selected suites pass; strict timing and native List gates remain open.** The [current QA report](../docs/qa/app-store-readiness-2026-10-16/REPORT.txt) owns the raw receipts, hashes and current local-build status. The current local app is 0.4.81 (137), direct-channel and locally ad-hoc signed; its final build/Search/install/live receipts pass within the scopes above.

The prior frozen core qualifies **144/146 native suites**: 138 full-run passes plus six test-only corrected default-temp reruns on identical production sources/resources and compiled core. A later bounded rich-import correction changes exactly two production files and their two regression suites. The pre-Inbox source has **17 unmodified targeted functional suite passes**, from separate default-Foundation-temp runs of seven affected suites and ten system/lifecycle suites; the latter also retains a failed eleventh preview-performance suite. All 170 production/resource inputs matched that pre-Inbox snapshot. The complete 146-suite registry was not rerun after the correction, so these are qualified separate cohorts, not one clean final full pass. The broad run's copied-wrapper fixture adaptation does not qualify product temporary-file performance; original failures remain retained.

**149 Python checks pass** (86 native tooling and 63 build/release checks), plus **57 offline performance-evidence controls** and eight standalone native fixture-adapter controls. Infrastructure checks are distinct from app workflow acceptance.

The six prior-core corrected default-temp suites pass outgoing snapshot security (109), Daily capture (212), timestamp presentation (331), tooltips (171), native Search input (597) and project browsing (75), retaining security/physical containment, width/pixel/anchor, typing and native navigation assertions. The later two-source bounded-import core passes storage (55), editor (64), Search input (597), scope (126), task conversion (183), card selection (93) and browsing (75): 1,193 reported checks. Its second default-temp run passes Domain (225), application lifecycle (79), preview lifecycle (153), task state (154), input lifecycle (136), Auto Capture service (112), sign presenter (105), management recovery (103), media (39) and window-draft durability (35). The additional strict preview suite in that 10/11 report remains failed. Immutable baseline receipts, exact patch/preimages and current focused source/module hashes remain separate.

The pre-Inbox resource diagnostic completes 22 native receipts and passes all 24 numeric host gates at 5,000/10,000 records. Overall qualification remains **NOT_VERIFIED** on this M5 Pro/48 GiB/macOS 26.6.2 host; minimum-Mac, controlled battery, genuine signed-product launch and full enabled Auto Capture energy coverage remain open. Pre-Inbox preview input/layout p95 **152.783 ms** and active-zoom runloop p95 **77.887 ms** fail the unchanged 50/33 ms limits. The pre-Inbox uninstrumented 600-second workspace run passes 50 ms input/layout at **34.962 ms** but fails 33 ms steady zoom at **49.554 ms**. It preserves 399 durable arrivals, including a 100-item burst, and 5,399 records; 34,723 timer intervals are represented in aggregate/phase statistics, without persisted per-interval arrays. The **25.259 ms** durable-save p95 is an observation, not a release gate. A pre-Inbox-core model-only first long-text search takes **1.07283 seconds**, with all 18 exact-result observations verified.

Native List reentrancy remains an unresolved stability gate. A separate pre-Inbox-core, child-instrumented Project diagnostic completes 933 canonical checks while reproducing 11 warnings; eight capped stacks show SwiftUI List updates and recursive AppKit row-height caching. It establishes no minimal safe production fix and is excluded from the 17 unmodified functional passes and all timing acceptance. Failed logger controls and an incomplete outer-sandbox launch remain disqualified evidence.

The pre-Inbox clean private-temp sandbox retry passes **31 checks across two processes** (12 save, 19 reopen/export), including real denial of ungranted fictional files and preserved originals/search/export. It is an **ad-hoc isolated fixture**, not the distribution-signed app; the earlier FinderInfo/FileProvider codesign failure before launch remains retained. The pre-Inbox unsigned Store Release build and packaging preflight pass, and Xcode Release smoke tests pass **2/2**, with frozen inputs. These do not create a signed archive or establish Apple approval. The replacement local Release 137 and fresh 887-check Search gate now pass, with installed/live verification recorded above. Exact distribution signing/install/upgrade, physical/minimum-OS/hardware, accessibility, policy parity and owner submission declarations remain open.

The initial incomplete baseline, root-guard/escaping errors, full-run failures, failed diagnostic controls and first sandbox codesign failure remain retained. Small synthetic filesystem diagnostics reproduced long atomic-rename waits outside DaBin, supporting investigation without waiving failures. Alternate copied-wrapper roots bind configured/canonical physical identity and exact hashes; default-temp resource results are separately qualified. Current geometry, normalize-once search, nearest-rank percentile and bounded rich-import corrections preserve full content, selection, reading anchors and unchanged performance budgets.

The app is **completely free, with no ads or in-app purchases**. The [submission pack](../docs/app-store/submission-pack-0.4.81-137-2026-10-16/README.txt) contains current English copy, icons and eight fictional-data native screenshots. Exact signed-product parity, public policy parity, owner declarations and final distribution acceptance remain unresolved. Preparing materials does not upload, submit or certify the app.

## Historical QA receipts

All dated sections below retain their original build, installation, source and test scope. Their references to “current”, “installed” or successful local gates describe that checkpoint only. They do not override the 16 October report or establish that build 137 passed those tests. Original failures and historical signing/upload states remain preserved.

## Historical full local QA, recovery and stress — 15 October 2026

DaBin **0.4.75 (130)** is installed and running locally. Four confirmed fixes preserve converted-task titles, unfinished drafts during retention, cleanup shutdown ownership, and reminder feedback after Restore/Undo. Draft models now live in `CaptureDrafts.swift`; focused review found no further actionable defect in these changes.

**137/138 native suites pass on identical production/resources**, combining 135 passes from the frozen comprehensive run with two fixture-only corrected reruns. Reconciled validation also passes 112 Python tests, three Store suites, 31 sandbox checks, two Xcode smoke methods and eight actual native picker cases. Recovery stress includes owned interruptions, fresh reopen comparisons and exact originals; all 12 routes are exercised. Original failed receipts remain retained.

All 24 numeric resource gates pass on the measured M5 Pro 48 GiB host. This is diagnostic rather than minimum-Mac acceptance. The 600-second zoom steady gate still fails at 53.361 ms against 33 ms; the first long-document query takes 1.117 s. Existing AppKit warnings remain, automated initial PDF snapshots fail despite a representative visibly correct native preview, and visible DOCX/RTF checks remain unverified. Physical sleep/wake, multiple displays, minimum supported Mac, controlled battery and distribution qualification are still open.

The installed app/helper hashes and strict signatures match the Release receipt; 701 original archive/preferences files are unchanged through installation, and Auto Capture preferences remain preserved after launch. Native robot focus/click opens the board while capture remains paused. At the QA close there had been no Git push or Apple upload; the later source/documentation publication is recorded in the evidence index folder. [Report and exact scope](../docs/qa/full-local-qa-2026-10-15/REPORT.txt), [structured results](../docs/qa/full-local-qa-2026-10-15/SUMMARY.json).

## Security and locality audit — 6 October 2026

DaBin **0.4.42 (97)** fixes marked-clipboard reads, pending capture exclusions, screenshot watcher descriptor/link handling, archive/backup directory privacy, preview-origin validation, updater redirects/cache paths, bounded ZIP validation, frozen package bytes and ownership-bound install/rollback. Local privacy declarations and wording are updated. The inactive legacy archive root is also protected with owner-only traversal.

**36 selected Store native suites, 4 direct native suites, 96 Python tests and 31 enforced sandbox checks pass.** A test-only PreviewLifecycle wrapper compile error was corrected; original failure evidence remains. Unsigned Store Release/preflight and local package fresh-install/replacement/backup, CRC/hash/signature and helper handoff checks pass. This was a selected security campaign, not a full registered-suite rerun; the historical strict zoom performance gate remains open.

The installed app and embedded helper match the frozen Release bytes (`14d251986c487911…`), strict signatures pass, and the relaunched live window is ready with Auto Capture paused and website previews off. Real archive aggregates match before/after isolated tests; post-install full byte identity is qualified because normal quit wrote the draft recovery file and launch intentionally tightened directory modes. No real capture-edit action or general clipboard read was performed.

Saved data has no separate app-level encryption. Clipboard markers/source attribution are best-effort; manual opt-in website previews and the direct channel's manual updater can contact external services. This audit does not prove every hostile same-user race, packet-level absence of traffic, universal physical other-app drops, or final distribution-signed Store acceptance. Nothing was published or sent to Apple. [Evidence, deployment and limits](../docs/qa/security-locality-2026-10-06/audit-report.json).

## Restrained zoom typography — 4 October 2026

All eight targeted native Release suites pass after separating font/line spacing from full preview scaling. Workspace text maps 75–200% zoom to 95–120% size; capture-detail titles/body stay capped at 28/17 points without shrinking at fixed window widths. Light/dark renders and narrow controls were checked. The installed main app and updater match the current Release receipt, with strict signature verification and a running local instance. This focused run follows the full QA below. [Evidence](../docs/qa/zoom-typography-2026-10-04/README.md).

## Full QA and navigation/viewport repairs — 4 October 2026

110/110 native suite executions pass against independently reconciled current inputs, plus 90 Python tests, 39 media integration checks and two Xcode smoke tests. The raw native runner invalidation is preserved: stale duplicate source/test copies appeared during validation, were retained outside the compile directories, and all 257 QA inputs plus all 110 compiled test artifacts were independently matched to the original run. Details and original failures are in the [full QA report](../docs/qa/full-qa-navigation-2026-10-04/README.md).

Fixed editor/caret restoration, deletion-history fallback, live-insertion scrolling, Explorer keyboard scroll ownership, project selection restoration, Week zoom anchoring and redundant text-preview saves. The ten-minute stress run saved 399 incoming captures and retained 5,399 records across five zoom/project cycles. Correctness passes; forced-layout input p95 56.1 ms and zoom runloop p95 71.0 ms still exceed the proposed 50/33 ms targets. Nonfatal AppKit row-height warnings and physical-device/minimum-OS gaps remain.

Direct Release and unsigned Store Release packaging pass. Local 0.4.31 (86) was rebuilt, installed, signature/hash verified and reopened; Inbox/Settings keyboard Back/Forward work in the installed app. Source fingerprint begins `82e8c05cd9c4`. No public release or Apple approval is claimed. [Exact receipt](../docs/qa/full-qa-navigation-2026-10-04/verification.json).

## Full local QA and Search input — 0.4.28 (83), 4 October 2026

All **93 registered native Release suites pass**, in a frozen-source full run with zero failures. The final four-line K mapping then passes six affected shortcut/navigation/Search suites. The new Search input regression passes **65 checks**, covering native typing/direct paste/Command-V, clear/refocus, immediate/animated reopen, refinement preservation and other-editor isolation. Global Search passes **105 checks**; project exports, local file actions, priority tags, native drag payloads, persistence and responsiveness are included in the full run.

Extended checks cover **39 media checks**, all **16 native render modes**, the **31-asset walkthrough**, privacy rendering, two Xcode smoke tests and a fully decoded **327-frame** robot animation. Offline verification passes **85 Python tests, 30 packaging checks and 13 draft metadata checks**, with deterministic project generation and syntax validation. Failed attempts and their repairs remain in the evidence.

The candidate excludes concurrent tutorial edits while preserving them in the shared workspace. All final focused native production/resource hashes match the signed Release build. Extended checks were collected before the last shortcut-only change; the default render is rechecked on final sources. Local installation, live Search results and bounded limitations are recorded in the [full QA report](../docs/qa/full-qa-2026-10-04/README.md). External-app drop completion and macOS 14/distribution runtime remain outside verified coverage; a known non-fatal forced-layout AppKit warning is documented.

## Distinct project card types — 0.4.27 (82), prepared 3 October 2026

Four focused Release suites pass, 852 checks, on the project-card source snapshot. The dedicated card suite adds 263 passing checks against the exact retained production module from that run: role precedence, live conversion/completion/reopening, preserved image bytes/pixels, independent selection, accessibility, and light/dark grid/320-point compact fixtures. Rendered fixtures were visually reviewed. [Verification](../docs/qa/project-card-types-0.4.27-2026-10-03/README.md).

**Not installed.** An independent chat changed robot production sources while the app was compiling; compilation stopped safely. The retained-module tests do not validate those newer robot edits. The installed app remains 0.4.26 (81); no archive or live preference was changed. Combined-source QA/build/installation require coordination with the concurrent robot work.

## Project header cleanup — 0.4.26 (81), 3 October 2026

Five focused native Release suites pass, **921 checks**, with unchanged inputs during the final run. Coverage includes one project heading, dropdown totals independent of filters, inherited task attachments, live notes, capture insertion/reassignment, long names and narrow-window action layout. An initial stale Search toolbar test was corrected without changing production Search. Native fixture renders were reviewed. [Evidence and limitations](../docs/qa/project-header-0.4.26-2026-10-03/README.md).

**0.4.26 (81) is installed and running locally.** Strict signature and installed executable hash match the build receipt. Live accessibility confirms the named-project dropdown and item count without the repeated heading/tagline. The previous app is backed up, Auto Capture remains paused, and no personal captures were edited. No remote publication or Store submission.

## Persistent project recording sign — 0.4.24 (79), 3 October 2026

All **11 selected native Release suites pass** with unchanged run inputs and zero failures. New controller coverage passes 31 checks; native sign rendering passes 53 checks. Existing capture service/presenter, lifecycle, motion, Quiet Orbit, drop, transition, visual consistency and timer suites also pass. Native fixtures verify fixed 10-point labels, connected grips, long-name truncation, paused states and expanded/timer boards. [Scoped verification](../docs/qa/project-recording-sign-2026-10-03/README.md).

**0.4.24 (79) is installed and running locally.** Strict signatures, main/updater hashes and the signed installed source fingerprint are verified. Live accessibility confirms the persistent project sign during capture and after closing the board; Paused retains the project. The original paused preference was restored. The previous app bundle is backed up. The capture-excluded live panel returned a white screenshot; native render fixtures supply visual evidence.

Verification covers the installed fingerprint `a888d106326a2bf3a09660f1b338b10408cb04a564b23f03af473d77a3341096`. A later shared build replaced the original receipt; a distinctly labeled reconstruction reproduces that fingerprint from the retained input hashes. Nine unrelated production views changed afterward and were preserved. The complete 79-suite regression, macOS 14 runtime and signed distribution were not checked in this feature cycle. [Installation](../docs/qa/project-recording-sign-2026-10-03/installation.json), [input attestation](../docs/qa/project-recording-sign-2026-10-03/build-attestation.json).

## Final TestFlight checks — 0.4.23 (78), 3 October 2026

Fresh full Release QA: **73/77 suites passed; four failed**, with the same 196-input native fingerprint as the previous passing run and no input changes during execution. The Mac was locked during the attempt. Failures concern robot hover key focus, Daily panel key focus, transition preparation, and a preview click; they remain failures pending an unlocked rerun, not a confirmed new production regression or a green result. [Raw report](build/qa/runs/20261003T120838504181Z/report.json).

Offline checks after the archive-path guard fix: **85/85 Python tests**, **30/30 static packaging checks**, and **13/13 draft metadata checks** pass. The guard now refuses parent-directory traversal before source-tree/File Provider checks; eight dedicated regression cases cover safe, missing, traversal, existing and symlink destinations. This tooling-only change alters the build inventory, not the native QA inputs.

The Store-specific compile and its exact packaging receipt are recorded in the [current TestFlight evidence](../docs/qa/testflight-0.4.23-2026-10-03/README.md). It is unsigned and is not a signed Sandbox runtime or distribution validation. Apple sign-in, a Mac Installer Distribution identity, signed-candidate testing, upload processing and beta review remain pending. No installed app/personal archive, Keychain, Apple account, public release or tester invitation was changed.

## Lighter Explorer and capture pipeline — 0.4.23 (78), 2 October 2026

All **77/77 registered Release suites pass**, with zero failures and unchanged final inputs. The [full report](../docs/qa/performance-0.4.23-2026-10-02/native-report.json) binds 196 QA inputs; the [Release receipt](../docs/qa/performance-0.4.23-2026-10-02/build-receipt.json) binds 139 build inputs. Offline checks pass: 77 Python tests, 30 source-packaging checks and 13 draft metadata checks. The generated project includes the new keyboard suite and passes deterministic regeneration.

The [final Explorer stress run](../docs/qa/performance-0.4.23-2026-10-02/stress-report.json) passes **518 checks** with 1,000 durable synthetic captures, 200 completed local previews, 90 live insertion/scroll bursts, 16 full-load scroll iterations, four complete native close/reopen cycles and five interrupted reversals. All receipt identities reopen. Of 2,048 independent main-queue probes, none exceed the unchanged one-second limit: maximum **350 ms**, p95 **108 ms**, versus **1,672 ms** and **323 ms** in the failed baseline. Peak observed RSS falls from **792 to 224 MiB**. Maximum save latency is 125 ms; maximum layout settle is 544 ms against the unchanged three-second limit. The 138-second run includes a minimum 135-second exercise, so duration is not a pure throughput benchmark. The real Auto Capture service separately passes **2,199 checks** across 296 private-clipboard events: 206 durable saves, ten intentional failures and 80 intentional cancellations; maximum heartbeat gap is 84 ms.

Changes remove full repository reloads after capture commit, defer full export formatting until invocation, restrict tooltip geometry to active controls, and replace retained lazy Explorer cards with native viewport-scoped rows. The focused native fixture materializes at most **20 rows** for 128 captures. New regressions prove **zero-point visible-card drift**, including after the temporary anchor expires, restore selected captures on both regroup directions, and exercise **45 actual Up/Down transitions plus Return** through recycled rows. A genuine click-without-keyboard-focus defect was found and fixed. Selecting a different project/filter, scrolling, keyboard input or resizing releases the passive reading-position anchor. User-facing robot motion is retained; its 1,362-check visual/motion suite passes.

Verification preserved unsuccessful attempts: the first optimization still exceeded one second and retained high memory; the first native List shifted cards being read; a transaction-only experiment did not solve that drift; keyboard focus was then corrected. The final stress harness only changes scroll-target lookup to reacquire and validate the currently attached table after regrouping. Capture data, action cadence, size/group/scroll sequences, controlled sleeps, watchdog and performance limits remain unchanged. A superseded full run was intentionally interrupted after 54 non-focus suites; it is not the final 77-suite receipt.

**Known diagnostic, not claimed fixed:** nine non-fatal NSTableView reentrancy warnings remain in the heavy forced-layout run. An isolated test-only logging hook captured the [actual warning stack](../docs/qa/performance-0.4.23-2026-10-02/native-table-warning.txt): the harness forces pending SwiftUI row updates, then AppKit's row-height cache recursively recalculates total span/table size. No DaBin viewport callback appears in that recursive path. The hook is not included in the app. This does not prove the warning cannot occur during normal layout; no crash, eight-second hang or failed responsiveness limit occurred in the final uninstrumented run.

**0.4.23 (78) was installed and verified during that cycle.** Strict signatures, installed version/source fingerprint and both main/updater hashes match the receipt. The previous app bundle is preserved at the recorded backup path. The old 0.4.22 process was sampled at 99% CPU in SwiftUI lazy-layout work; normal quit timed out and that exact process was terminated before replacement. The updated app responds to Settings, Explorer scrolling and expand/restore; a subsequent process snapshot showed 0.1% CPU. Auto Capture remains paused, tooltips enabled and the original Inbox restored. Personal captures were not opened, copied, edited or used as stress data, and the general clipboard was not used. The installer touches only the app bundle; the personal archive was not independently byte-inventoried.

These results are ARM64/macOS 26.6.2 with SDK 27, not macOS 14 runtime or signed-distribution approval. The exact original hang has not been deterministically reproduced, and small synthetic files do not cover large-payload/OCR pressure or hours-long operation. Queue-delay/RSS measurements are not compositor FPS or proof of no memory leak. No universal freeze-prevention, App Store approval, public binary release, commit or push is claimed. [Durable verification and limitations](../docs/qa/performance-0.4.23-2026-10-02/verification.json).

## Stability and stress audit — 0.4.22 (77), 2 October 2026

**Functional regression passes; heavy-load responsiveness does not pass.** All **76/76 registered Release suites** pass with zero failures in the [full native run](build/qa/runs/20261002T083738589730Z/report.json). All 194 QA inputs and 138 installed-build inputs still match their receipts. Offline checks also pass: **77/77 Python tests**, **30/30 source-packaging checks**, and **13/13 draft metadata checks**. This is not App Store approval.

The [extended Explorer soak](build/qa/stability-2026-10-02/runs/20261002T084630774701Z/report.json) completes 1,000 synthetic automatic receipts, 200 local image previews, 90 live insertion/scroll bursts, resizing, four full close/reopen cycles and five interrupted reversals in 272 seconds. All 1,000 receipt identities reopen durably and all previews complete; no crash or eight-second watchdog hang occurs. However, **five of 1,874 independent main-queue probes exceed the unchanged one-second limit**: maximum **1.672 seconds**, p95 **323 ms**. The suite exits with failure. Peak observed RSS is **792 MiB**; retained models/views and system caches mean this is not proof of a leak. Layout-settle maximum is 307 ms against a separate three-second limit. This is queue-service latency under synthetic load, not a direct input/FPS measurement or reproduction of the earlier live freeze; the fixture also exercises widths below the usual production minimum.

The separate [Auto Capture queue stress](build/qa/stability-2026-10-02/runs/20261002T085138248159Z/report.json) passes **2,199 checks** across **296 observed events**: 206 expected durable saves, ten intentional missing-file failures, and 80 intentionally canceled pending events. Pause/resume and shutdown/restart recover correctly, including project/content snapshots, ordering and persisted reopen. Maximum measured main-actor heartbeat gap is 73 ms. It uses the real capture service with a private named clipboard and small synthetic text/TXT payloads, separately from the Explorer UI soak.

No production code, registered test source, installed app, personal archive or real clipboard was changed for this audit. The supplemental harnesses and raw evidence are under ignored `native/build/qa/stability-2026-10-02/`; one initial harness-only compile error was corrected without changing performance limits, and that failed attempt remains recorded. The installed version remains 0.4.22 (77), with app/helper hashes matching its receipt. Large-payload/OCR pressure, hours-long operation, the original live freeze and minimum-OS runtime remain unverified. **Further Explorer performance work is needed before a stability sign-off.** [Durable result summary](../docs/qa/stability-0.4.22-2026-10-02/verification.json).

## Auto Capture / Explorer responsiveness — 0.4.22 (77), 2 October 2026

Twelve targeted Release suites pass in the [main regression run](build/qa/runs/20261002T082359108448Z/report.json). Its new Explorer stress fixture was subsequently extended to the exact production native host; the [final stress run](build/qa/runs/20261002T082948691261Z/report.json) passes 114 checks. Production inputs remain unchanged between these runs and match the installed Release receipt. This is not a full 76-suite run.

Coverage includes 128 fictional automatic receipts, late local previews, selected-image preservation, task cards, multiple paste destinations, tooltips, sixteen live insertion bursts, narrow/wide resize boundaries, scrolling, close/reopen and reversal. An independent background watchdog bounds a main-thread hang. Empty-feedback tests prove 1,000 no-op cleanup calls produce no invalidations; real message expiry/cancellation still works. Native card checks retain complete images and accessible controls.

The original installed process used a full core in SwiftUI Explorer lazy-layout transactions. Both synthetic pre-fix baselines passed; there is no deterministic before-fail/after-pass reproduction of that live hang. The patch removes identified layout/lifecycle hazards without claiming universal freeze prevention. The unresponsive process was terminated for replacement; version, signature, source fingerprint and executable hashes verify locally. Settings and Explorer scrolling/expand/restore respond. Auto Capture remains paused; personal captures and clipboard were not used as stress fixtures. [Release notes](../docs/RELEASE_NOTES_0.4.22.md), [verification](../docs/qa/autocapture-freeze-0.4.22-2026-10-02/verification.json).

## Robot-led full-view motion — 0.4.21 (76), 2 October 2026

Eleven selected Release suites have passing current-source evidence: ten unchanged suites in the window/artwork run plus the final corrected `RobotCloseVisualTests` run. The latter passes 1,359 checks and records eight actual native 2× opening/closing videos across compact/expanded light/dark fixtures. The earlier run's overall failure is the superseded visual fixture only; exact accepted suites and current-input verification are recorded separately. This is not a new full 75-suite run.

Review covers canonical face/body proportions, articulated hands, exact and moving/mirrored source alignment, transparent rail masks, synchronized clocks, early cancellation, late/compact reversal continuity, once-only cleanup, final-size hosted content, stage padding, Reduce Motion and existing header/resize/timer behavior. A real transformed-frame rail-mask defect was fixed. Recording CPU readback is measured separately from animation timestamps; expanded opening has approximately 133ms maximum sample gaps, almost entirely explained by 131ms readback, while compact gaps stay below 38ms. These are actual presentation samples, not compositor FPS. Expanded opening permits measured readback plus 25ms up to an absolute 180ms; all other recording limits and direct real-time assertions remain intact. Fixed-time late-reversal sampling was replaced with bounded observation of the actual fading pose. Earlier failures remain diagnostic evidence.

**0.4.21 (76) is installed and running locally**, with strict signatures and matching version, source fingerprint and app/helper hashes. Normal quit and guarded replacement preserved the previous app bundle. Settings confirms retained tooltips, paused Auto Capture, Quiet mode off and island placement; live expand/close/reopen/restore commands and Back to Inbox were exercised without editing captures. The app's capture exclusion yielded a blank native screenshot, so appearance review uses fictional native renders. No personal archive byte audit, live FPS benchmark, minimum-OS runtime or distribution approval is claimed. [Release notes and actual MP4 previews](../docs/RELEASE_NOTES_0.4.21.md), [exact verification receipt](../docs/qa/robot-motion-0.4.21-2026-10-02/verification.json).

## Project/date document search — 0.4.20 (75), 2 October 2026

All **75/75 registered Release suites pass**, with zero failures and unchanged final native/resource/test inputs. The full [Release report](build/qa/runs/20261002T035357812889Z/report.json) matches all 193 current QA inputs; all 138 Release build inputs and the installed app/helper executables match the frozen build receipt. New coverage includes **98 scoped-search checks** and **138 DOCX checks**, alongside 91 existing local-content checks and 224 native header checks. Synthetic managed documents contain matching text absent from filenames. Project/date/source/type intersections, live task attachment inheritance, Unfiled, edited scratchpad dates, DST/inclusive calendar ranges, result/Back draft restoration and compact native date-control interactions pass. Fixtures use isolated archives and preferences, not private captures.

Live upgrade verification exposed a compatibility guard rejecting valid old v1 terminal text indexes. The store was preserved. The corrected shared validator accepts completed v1/v2 indexes and still rejects pending nonzero, terminal zero, negative and future versions. Persisted reopen, local backup/restore, readable-record/original-byte preservation and targeted DOCX-only reindex fixtures pass. Earlier failed attempts remain diagnostic evidence; only the final corrected-source full report is green. Independent read-only review found no actionable scope, migration or local-only parsing regression.

**0.4.20 (75) is installed and running locally**, with strict signatures and matching version/source fingerprint/app/helper hashes. Settings, retained project search, actual date-range popover, tooltips enabled and Auto Capture paused were checked live. All dates and the original Inbox were restored. Both replacements followed normal quits, with previous bundles backed up. The installer does not modify the archive; no private capture query/open/copy/edit was used and the personal archive was not independently byte-inventoried. Local indexing may update disposable text metadata; source documents and receipt dates are not rewritten by extraction. This is ARM64/macOS 26.6.2 verification with SDK 27, not minimum-OS or signed-distribution approval. No commit/push, public binary release or Store submission was made. [Search behavior and format limits](../docs/RELEASE_NOTES_0.4.20.md), [exact verification receipt](../docs/qa/search-0.4.20-2026-10-02/verification.json).

## Mac App Store preparation — 0.4.19 (74), 2 October 2026

**73/73 final registered Release suites pass**, with **87,546 reported assertions**, zero failures and unchanged native/resource/test inputs. Many checks measure pixels and choreography, not independent user journeys. Final synthetic PDF/RTF/moving-video integration passes **39/39** without network access. **77 offline Python tests** pass: 30 direct-distribution, 15 metadata and 32 Store packaging regressions. A subsequent packaging-only archive-versus-distribution correction passes the focused UpdateConfiguration suite's 27 checks; it did not alter native production code/resources or weaken final Store signing gates. [Exact receipts, logs, fingerprints and scope](../docs/qa/app-store-2026-10-02/tests/README.md).

The preparation updates the privacy manifest for app-owned timestamps, the robot-sign disclosures and bundled-policy date, optional-manual-preview copy, provisioning safeguards, source-bound Store packaging checks and listing/reviewer drafts. The full functional test module enables direct updates; Store-only Xcode compilation and final signed Sandbox execution are distinct gates. Tests ran on ARM64 macOS 26.6.2 with Xcode/SDK 27 and target macOS 14; this does not prove macOS 14 runtime compatibility. No installed DaBin app, personal archive, real clipboard, system notification, account or public release was changed. [Current Store readiness and outstanding gates](APP_STORE_READINESS.md).

Following the owner's authorization, approved source, guide and QA documents were pushed to GitHub main (`650ecf6`). Both public policy URLs returned HTTP 200, and the raw corrected policy exactly matches the source hash/bytes. [Publication receipt](../docs/qa/app-store-2026-10-02/publication.json). Earlier unpublished/pending-policy observations below are historical; no new binary download, installed-app replacement or App Store upload/submission is claimed.

## Continuous window corners and resize grips - 0.4.19 (74), 2 October 2026

All **18 selected Release suites pass across two frozen-input reports**: the 17 valid passing suites in the [batch report](build/qa/runs/20261001T215857193709Z/report.json), excluding its failed close recording, plus the [final focused closing run](build/qa/runs/20261001T221215692673Z/report.json) with **400 checks**. The passing-suite and build inputs match current production. This is combined targeted coverage, not a claim that the earlier batch itself was all green.

Preliminary expanded CPU recordings missed the required density or narrow late-fade interval. Replacing the full-surface gradient/mask with a vector rim avoided that extra composite, and a [separate vector run](build/qa/runs/20261001T215719866001Z/report.json) already passed 372 unchanged checks. The final test-only sampler correction schedules from before rendering, yields the run loop for 1 ms when overdue and reads presentation metadata before expensive CPU capture. The recorder still requires at least 12 moving frames, eight changed frames, gaps below 0.12 seconds and complete native 2× encoding. A second actual close directly checks the original hold/fade thresholds in their observed time bands: opacity above 0.95 at 60–78% of duration, below 0.8 at 90–100%, finite uniform head scale and once-only completion at the hidden endpoint. No production motion contract or assertion threshold was weakened. These offscreen recordings are not live compositor FPS measurements.

The new chrome suite passes **50,904 assertions**, mostly per-pixel coverage, with **16 actual native resize drags** across all four edge middles and four corners in compact and expanded safe-area windows. Actual frame geometry, opposite anchors, once-only release and stale-event rejection pass. Exact outward-top header probes preserve close/project button clicks. Shared continuous 21-point paths match the SwiftUI board, reveal mask, outline and hollow vector rim; the old secondary circular clip is absent. Eight compact/expanded light/dark fixtures produce 16 native Board/mask PNGs at 1×/2×. Every corner has 45 fractional-alpha pixels at 1× and 95 at 2×, with no opaque square steps or transparent interior gaps in sampled coverage. Backing-scale changes update native vectors/masks without changing geometry or rasterizing the interactive board. [Chrome report](build/qa/window-chrome/240AD841-8F51-4356-96A0-210E88B8CE3F/report.json).

**0.4.19 (74) is installed and running locally.** The ARM64 Release build, strict signatures and installed app/helper hashes match the frozen receipt. Settings confirms the version, tooltips remain enabled and Auto Capture remains paused; the retained project and compact Explorer return after Expand/Restore. DaBin quit normally before guarded replacement, with 0.4.18 backed up. The installer did not modify the archive; the personal archive was not independently byte-inventoried. This is targeted local verification, not a full distribution review. Public downloads remain 0.3.18. [Release notes and four actual native QA preview MP4s](../docs/RELEASE_NOTES_0.4.19.md), [installation evidence and limitations](../docs/qa/local-install-0.4.19-2026-10-02/verification.json).

## Two-second UI messages - 0.4.18 (73), 2 October 2026

All **20 selected Release suites** passed against unchanged final inputs. The new notification suite passes **54 checks** for the exact monotonic boundary, identical restarts, out-of-order canceled callbacks, manual dismissal and shutdown. Actual offscreen Board/Detail/Settings feedback disappears from native accessibility; two reviewed 2× Board renders show the banner before expiry and no leftover slot afterward. Raw diagnostics, persistent unsaved Detail errors, capture snapshots and original bytes remain intact. Clipboard cleanup success expires; repeated identical export failures get a fresh Board receipt, and a newer failure survives the old success-dismiss deadline. Existing reminder, task timer, tooltip, export, workspace, header, layout and Explorer regressions pass.

The frozen ARM64 Release build, build/QA hashes, deterministic project and whitespace checks pass. A preliminary compile was invalidated by a review correction and preserved previous output; the subsequent build passed. **0.4.18 (73) is installed and running**, with strict signatures and matching app/helper hashes. Settings confirms the version, tooltips remain enabled, Auto Capture remains paused and Explorer is restored. DaBin quit normally before replacement, with 0.4.17 backed up. No personal capture/timer action was used to trigger feedback; the installer did not modify the archive. The personal archive was not independently byte-inventoried. Persistent recovery/form state and click-to-dismiss task alarms remain; macOS controls system notification duration. This is targeted local verification, not a full distribution review. [Release notes](../docs/RELEASE_NOTES_0.4.18.md), [installation evidence and limitations](../docs/qa/local-install-0.4.18-2026-10-02/verification.json).

## Preview-led Explorer cards - 0.4.17 (72), 2 October 2026

All **14 selected Release suites** pass across two unchanged-input reports. Thirteen existing suites cover Explorer query/transfer, native wide/compact navigation, preview cache, task conversion/focus, timer robot, collection cards, theme, timestamp, preview-open and redesign behavior. The new Explorer presentation suite passes **267 checks** and produces **14 actual native 2× card PNGs** in isolated offscreen windows: landscape 220/320/380 points light/dark, portrait narrow/wide, visual tasks, compact text, missing derivative and long inherited attachment labels. Complete-image corner pixels, large preview geometry, readable title/receipt/category, independent header actions, unique adaptive footer, once-only selection and unchanged fictional capture snapshots/file bytes pass. The readonly inherited project group does not expose AXValue through the fixture's in-process selectors on this SDK; its real label/geometry and exact parent ownership are checked separately, while editable picker values remain exact. An unsupported fixture assumption and diagnostic string were repaired without production changes.

The ARM64 Release build, current build/QA hashes, deterministic project and whitespace checks pass. **0.4.17 (72) is installed and running locally**, with strict signatures and matching main/helper executable hashes. Incidental Finder metadata in the workspace build required metadata-free copy verification, which the guarded installer performs before replacement. Settings confirms the version; tooltips remain enabled and Auto Capture remains paused. Explorer is open with its selection/copy/trash controls available. A normal quit preceded installation, with 0.4.16 backed up. The installer did not modify the archive; the personal archive was not independently byte-inventoried. This is targeted local verification, not a full distribution or live FPS review. [Release notes and actual previews](../docs/RELEASE_NOTES_0.4.17.md), [installation evidence and limits](../docs/qa/local-install-0.4.17-2026-10-02/verification.json).

## Task timer alarm robot - 0.4.16 (71), 1 October 2026

All **27 selected Release suites** pass against unchanged final inputs. The new task timer robot suite passes **162 checks** for three-word title handling, island/fallback geometry, persistent alerts, queued expiries, separate same-task runs, durable expiry failure/retry, acknowledgement without task completion, interruption and shutdown. Complete application-coordinator integration uses isolated fictional tasks, temporary preferences/archive and injected displays. Native accessibility press and own-window mouse handling work during entry; independent timer suspension avoids Auto Capture ownership races. Six actual 2× production Core Animation PNGs cover normal entry/hold and reduced-motion hold in light/dark. Reviewed resting poses preserve the canonical character with two holding arms, a readable clock/sign and no clipping. Initial fixture-only JSON key-order and offscreen finite-animation sampling assumptions were corrected without weakening production-state or task-data checks.

The optimized ARM64 Release build, current build/QA input hashes, deterministic project and whitespace checks pass. **0.4.16 (71) is installed and running locally**, with strict signatures and matching app/helper executable hashes. Settings confirms the version; tooltips remain enabled, Auto Capture remains paused and the previous Inbox view was restored. A normal quit preceded guarded replacement, with 0.4.15 backed up. The installer did not modify the archive; no personal timer was started for verification, and the personal archive was not independently byte-inventoried. Native rendering is not a live frame-rate measurement. This is scoped local verification, not a full distribution review. [Release notes and actual previews](../docs/RELEASE_NOTES_0.4.16.md), [installation evidence and limitations](../docs/qa/local-install-0.4.16-2026-10-01/verification.json).

## Preview-led collection cards - 0.4.15 (70), 1 October 2026

All **21 selected Release suites** pass across two frozen-input reports: 20 existing regressions and the new collection presentation suite. The latter passes **350 checks** for four-preview bounds, stable visual selection, narrow layouts, theme rendering, real accessibility expansion/collapse, saved batch presentation and unchanged fictional capture/file data. Twelve actual 2× production-view PNGs cover collapsed hour/batch cards at 200/350 points and expanded 650-point cards, in light and dark. Reviewed cards give previews most of the overview, keep count/time readable, and retain the existing item controls. Initial fixture-only SDK and animation-sampling errors were fixed without production changes or weaker containment checks.

The optimized ARM64 Release build, current build/QA input hashes, deterministic project and whitespace checks pass. **0.4.15 (70) is installed and running locally**, with strict signature verification and matching app/helper executable hashes. Settings confirms the version, and an actual hourly collection expands/collapses live. Auto Capture remains paused, tooltips remain enabled, and the previous Inbox view was restored. A normal quit preceded guarded replacement, with 0.4.14 backed up; the installer did not modify the archive. The personal archive was not independently byte-inventoried, and these view fixtures are not an FPS benchmark. This is scoped verification, not a new full distribution review. [Release notes and actual previews](../docs/RELEASE_NOTES_0.4.15.md), [installation evidence and limitations](../docs/qa/local-install-0.4.15-2026-10-01/verification.json).

## Coordinated full-screen robot closing - 0.4.14 (69), 1 October 2026

All **20/20 selected Release suites** pass against unchanged current inputs. Closing now lasts 0.78 seconds with inward preparation, compact-character gathering and a final shrinking tuck; the content transform/fade key collision is fixed. The new visual suite passes 372 checks across compact/expanded light/dark production fixtures, including live presentation paths/opacities, late and mid-fill reopening, hidden cleanup and complete decoding of four locally encoded MP4s. Reviewed actual phase frames keep the canonical head intact, contract the content with the frame and avoid a sudden full-size metallic backing plate. Expanded CPU preview capture has roughly 0.10-second gaps and is not a live frame-rate benchmark.

The ARM64 Release build, current build/QA input hashes, deterministic project and whitespace checks pass. **0.4.14 (69) is installed and running locally**; the app and helper match their build receipt and the installed bundle passes strict signature verification. The previous app exited normally and its bundle was backed up. Settings confirms the new version; the actual expanded board closes to hidden while DaBin remains running, reopens and returns to compact Inbox. No captures or capture/theme preferences were edited. This is scoped verification, not another full distribution review. [Release notes and actual MP4 previews](../docs/RELEASE_NOTES_0.4.14.md), [installation evidence and limitations](../docs/qa/local-install-0.4.14-2026-10-01/verification.json).

## Capture-trail cleanup and pending GUI updates - 0.4.13 (68), 1 October 2026

All **16/16 selected Release suites** pass against the current build inputs, including 76 native redesign interactions, 66 provenance checks and the tooltip, preview-click, timestamp and robot regressions. The optimized ARM64 app and embedded helper match their build receipt; the installed bundle passes strict signature verification. **0.4.13 (68) is installed and running locally**, with the version confirmed in Settings and responsive Settings → Back navigation. Visible cards no longer expose manual add-paste controls. The previous 0.4.8 app bundle was backed up, and its unresponsive process was force-quit only after explicit user permission. The installer did not modify the archive. This is scoped verification, not another full 59-suite distribution review. Public publication and identification of the separate two-second messages remain pending. [Release notes](../docs/RELEASE_NOTES_0.4.13.md), [installation evidence](../docs/qa/local-install-0.4.13-2026-10-01/verification.json).

## Release review - 0.4.6 (61), 1 October 2026

All **59/59 final Release suites** and **25 public-distribution Python tests** pass. The reviewed app fixes relocated capture feedback, stale reminder recovery, invisible shelved task attachments and pre-sign updater receipt binding. Standalone ARM64 and unsigned Xcode Release builds, 26 Store source packaging checks, deterministic project and whitespace checks pass; all 109 shared build/QA inputs match. Forty native fictional renders were produced, and the one-page guide was updated and rendered. **0.4.6 (61) is installed and running locally**, with all 40 records and 16 originals unchanged. **Public download publication remains pending Apple signing/notarization authentication**, and current public links still contain 0.3.18. [Evidence and limitations](../docs/qa/release-review-2026-10-01/README.md).

## Quiet Orbit UX/UI — 0.4.5 (60), 1 October 2026

All **15/15 targeted Release suites** pass. Seven native poses in both backgrounds, usable hardware-excluding drop targets, quiet idle, ten reactions, exact counts, interruption recovery, Reduce Motion, capture and Inbox calendar regressions are verified. ARM64 build, strict signature, deterministic project, whitespace and source/executable checks pass. **0.4.5 (60) is installed and running**; Settings confirms the version and preserved island preference. All 40 capture records and 16 attachment originals are unchanged. [Evidence, changed files and limitations](../docs/qa/quiet-orbit-2026-10-01/README.md).

## Inbox Day / Week — 0.4.5 (59), 1 October 2026

Inbox now exposes a labeled Day / Week toggle; To organize retains the original undated queue. All **6/6 focused suites** pass, including 199 native header interactions and 143 weekly state checks. A small accessible hit target found in the first run was corrected. Three fictional compact renders, ARM64 Release build, deterministic project, whitespace, signature and source/executable checks pass. **0.4.5 (59) is installed and open in Week** after live Inbox → Week → Day → Week verification. All 40 existing records and 16 attachment originals are unchanged. [Detailed evidence](../docs/qa/inbox-calendar-2026-10-01/README.md).

## Visible caption trash — 0.4.5 (58), 1 October 2026

Small trash controls are directly available on capture/task cards, including minimized cards, Explorer, weekly cards and attachments. All **6/6 focused suites** pass, including native confirmation, cancellation, selected-record deletion and Undo checks. ARM64 Release build, deterministic project, whitespace, strict signature and source/executable matching pass. **0.4.5 (58) is installed and running locally**, with visible trash controls verified through accessibility. A private backup verified 228 files; all 40 original records and 16 original attachments are preserved, with one expected focus timer expiry. [Evidence and scope](../docs/qa/capture-trash-2026-10-01/README.md).

## Corner resizing and display movement — 0.4.5 (57), 1 October 2026

The final targeted ARM64 Release run passes **9/9 suites**, including 37 new native mouse-handler checks and 83 frame/geometry checks. All four visible corners resize both dimensions with stable opposite anchors, and partial cross-display release follows the pointer on two attached screens. Existing weekly/filter/header/Workspace/robot-transition checks pass. A compact-filter movement regression found during QA was corrected. Release build, deterministic project, static packaging, strict signature and installed source/executable checks pass.

**0.4.5 (57) is installed and open locally.** The private backup verified 228 files; all 40 original captures retain their content and user metadata, and 16 attachment originals are byte-identical. One preview completed normally on launch. [Detailed verification and platform limitations](../docs/qa/window-resize-2026-10-01/README.md). No GitHub or TestFlight publication was performed.

## Open Design redesign — 0.4.4 (56), 30 September 2026

The final optimized ARM64 run passes **57/57 suites** with no source changes during execution, including 79 task timing/recovery checks, 66 provenance/export checks, 14 project-policy checks and 47 native redesign interactions. Forty production-view renders cover both themes and compact/expanded layouts. Native keyboard interactions, project creation/cancellation, task conversion, timing editors and manual paste history pass. Release compilation with warnings as errors, deterministic project validation, source packaging checks and strict signature verification pass.

**0.4.4 (56) is installed and running locally.** All 108 shared QA/build inputs and the installed executable match the final Release build. Settings and Explorer were checked in the running app. A verified private backup preceded installation; all 26 existing captures retain their identities and fields except schema metadata, and 13 attachment originals remain byte-identical. [Full evidence, before/after renders, changed files and platform limitations](../docs/qa/open-design-2026-09-30/README.md). This build has not been published to GitHub or TestFlight.

## Explorer — 0.4.3 (55), 30 September 2026

The final optimized ARM64 run passes **53/53 suites**, including the new archive (56 checks), transfer (69) and query (16) suites and 209 native workspace checks. Twenty production Explorer renders cover five sizes, two themes and both browsing modes. Release compilation, generated-project validation and strict signature verification pass. **0.4.3 (55) is installed and running locally** with a matching release executable. All 20 pre-existing capture identities and eight managed attachment originals are preserved after migration; a verified private backup was taken before launch. Full evidence, scoped live verification, performance measurements and remaining limitations are in the [Explorer QA report](../docs/qa/explorer-2026-09-30/README.md). This change has not been published to GitHub or TestFlight.

## Responsive capture detail — 30 September 2026, build 54

Focused QA: **3/3 suites, 522 checks** (WorkspaceWindow 193, CaptureTaskConversion 173, DailyCapture 156). Twenty-four responsive renders and twenty-four preview-fit renders pass. All sixteen image/document fit samples retain their corner markers; PDF raster samples are layout-only. Native editing state survives compact/wide/short resize; Save stays reachable. Release build, generated-project check and strict code-signature verification pass. Installed and relaunched **0.4.2 (54)** with matching executable hash and original capture reopened. This was a focused cycle, not a new 50-suite full run. See [complete evidence and limitations](../docs/qa/responsive-detail-2026-09-30/README.md).

## Readability and usability — 0.4.2 (53), 30 September 2026

The final full ARM64 Release run passes **50/50 suites**, with no source changes during execution. Fixed narrow long-project layouts, selected-accent contrast, search scope reset/recovery, composer destinations, project scroll restoration and checklist feedback. Added solid navigation/status surfaces and an opacity reset. Verification includes 66 native renders per build, live scoped-search interactions, 621 theme checks, 170 header checks, 162 Workspace checks, 243 window checks across two connected screens, and 19 connected workflows. Build, deterministic project validation, 26 static packaging checks, strict signature and installed input/executable hashes pass. Build 53 is installed and running; immediate search typing, Return, clearing and Back were verified in that app. [Full report, before/after and limitations](../docs/qa/readability-2026-09-30/README.md).

## Compact header — 0.4.2 (52), 30 September 2026

Reduced the primary header to two rows and roughly 55 fewer vertical points. ProductFoundation (49 checks), UpdateConfiguration (27), WorkspaceWindow (130), and the final HeaderInteraction (159) pass across the recorded focused runs. Final Release build, input hashes, installed executable, 36 native renders, deterministic project inventory and whitespace validation pass. The standalone test runner could not acquire keyboard focus; immediate Search focus/typing, clearing and Back were verified in the installed app through native interaction. [Evidence and before/after images](../docs/qa/compact-header-2026-09-30/README.md). This is targeted layout verification, not another full QA cycle.


## 30 September 2026 — 0.4.2 (51) product review, installed locally

The full optimized ARM64 run passed **50/50 suites**. A subsequent real App Sandbox ZIP export exposed a permission failure in sibling staging; the single-file production fix uses Foundation's replacement directory. The final affected **3/3 suites** passed (188 checks), including source-matched connected workflows and native Workspace layout. Final Release compilation with warnings as errors, deterministic project validation, whitespace checks, and all 26 source-packaging checks passed.

The installed executable matches the final build receipt and passes strict signature validation. Live Settings shows **0.4.2 (51)**. Clean quit/restart, preserved draft, expansion/restoration and reopen context were verified. Nineteen existing readable capture records retained their prior fields except schema version; seven referenced originals remained byte-identical. The previous app, archive and preferences were backed up. No synthetic captures were added to personal history.

The review includes 40 baseline and 36 final native renders, real isolated workflows, minimum-size and two-display native checks, and 10,000-record measurements. This is expert evaluation, not recruited-user feedback; VoiceOver, physical display disconnection and distribution approval remain unverified. [Completed product review and exact evidence](../docs/review-2026-09-30/REVIEW-RESULT.md).

## 29 September 2026 — 0.4.0 (48) installed and GUI blockers resolved

The guarded installer updated the local app, retained its previous bundle, and preserved a private prelaunch archive/preferences backup. All 165 archive files were unchanged before first launch; a subsequent read-only comparison preserved existing fields in 29 capture payloads apart from schema metadata, and all 13 attachment originals remained byte-identical. Strict signature, ARM64, executable hash and all 96 build inputs match the installed build receipt. Live Settings inspection confirms **0.4.0 (48)** and **Get updates**.

The four previously unresolved GUI suites now pass **425 checks** across two focused runs. Window focus, Daily capture routing and robot transition checks passed in the unlocked session. Header inspection required a test-only public accessibility initialization correction; no assertions were removed. This is focused verification, not a new complete-suite run. Historical failures below remain recorded, and their earlier installation blockers are now resolved. No public installer or 0.4.0 TestFlight release is claimed.

[Installation, data-preservation checks and GUI regression evidence](../docs/qa/local-update-2026-09-29/README.md).

## 29 September 2026 — playful physical island, 0.4.0 (48)

Added planted hands, one-handed snack swings, slip-and-catch, ledge shuffles,
upside-down idle peeks and a hands-last pull-up retreat. The larger animation
stage has a stable central interaction area and click-through margins; board
expansion begins at the body. Display changes preserve only unfinished feedback.

Standalone ARM64 and Xcode Release builds passed. The actual native animation
preview is 14.4 seconds / 431 verified frames. All eight targeted motion,
choreography, presenter, drop, lifecycle and quick-access suites passed. Two
window suites retain hover-focus and actual-visibility failures while the Mac
is locked; GUI verification is not green. The guarded installer refused to
replace the running app, so this candidate is **not installed or published**.

[Video, review, build and regression evidence](../docs/qa/island-playground-2026-09-29/README.md).

## 29 September 2026 — 0.4.0 work-inbox candidate

The native UI now has Today, Library and Follow-ups, global search, explicit Add/More actions, pins/projects, independent capture channels, global shortcuts, Quiet mode, recoverable deletion and local archive backup/restore.

Both optimized standalone and unsigned Xcode Release builds succeed. All 33 non-focus suites pass; the complete run is **36/40 suites passing**, with four live focus/accessibility/visibility checks still unresolved while the Mac is locked. The full GUI suite is **not green**. Twenty-six isolated light/dark native renders were produced and reviewed. The build and regression inputs match.

The guarded installer refused to replace a running DaBin process. The candidate has **not been installed or published**, and the user's live archive was not opened by the new build. [Current evidence, failures and remaining steps](../docs/qa/work-inbox-2026-09-29/README.md).

## Full QA and reliable macOS reopen — installed correction

A live relaunch audit found that DaBin ignored macOS reopen events whenever AppKit
still described its floating panel as visible. An occluded, transparent or
off-display panel can retain that flag, making the app appear not to relaunch.
Every explicit reopen now restores Daily through the existing controller. The
lifecycle suite covers both values of AppKit's visible-window signal.

The exact corrected source passed **36/36 optimized Release suites**, including
**54 application lifecycle checks**, 214 native window checks on two displays, 27
robot transition checks, 31 robot-frame checks and 956 capture-reaction checks.
The final native visual pass produced **62/62 valid production-view renders**.
Standalone ARM64 and Xcode Release builds passed, as did all **26 Store source
packaging checks** and deterministic project/whitespace validation.

The corrected standalone build was installed locally with a backup. Its strict
signature, ARM64 architecture and source fingerprint were verified; all 99 existing
archive files were byte-identical before and after installation. A real macOS reopen
event reused the running process and exposed the full accessible Daily interface.
[Evidence and distribution limits](../docs/qa/full-cycle-reopen-2026-09-24/README.md).

Apple Distribution signing and App Store Connect validation remain external release
gates. The installed standalone build is locally ad-hoc signed.

## Robot island and application transformation — source update

Implemented a generation-guarded lifecycle, ten distinct shuffled eating reactions,
exact semantic-action burst counts, independent board/manual-interaction priority,
notch and external-display positioning, a continuous native robot app frame, reverse
closing, clamped gaze and Reduce Motion. The original live hosting view remains
mounted and its content width, themes and transparency are preserved.

The full optimized Release regression run passed **36/36 suites**. Visual review then
found a content/frame alignment issue; after correction, all **7/7 affected native
frame/window suites** passed on unchanged final sources, including 31 frame checks,
27 transition checks and 214 general window checks across two attached displays.
The Release Xcode build passed with signing disabled. Native robot rendering checks,
input fingerprints, screenshots and limitations are in the
[robot QA record](../docs/qa/robot-island-2026-09-24/README.md).

This source update has not been packaged as a signed installer or published as a
new GitHub Release. macOS cannot universally exclude visible panels from every
external screenshot/recording API; the success animation starts after persistence
and never displays private capture contents.


## Mac App Store preflight — local build 0.3.18 (45)

The final local Store review added a one-time first-launch Daily presentation and a persistent menu bar item with Open Daily, live Auto Capture state, Pause/Resume, Settings and Quit. It also forces a solid board when macOS Reduce Transparency is enabled, announces export results to VoiceOver, declares the export-compliance answer in the bundle, moves Store archives outside the File Provider source tree, rechecks the archived app, and rejects quarantine metadata recursively. The bundled privacy renderer was corrected to require all nine current policy topics.

The exact amended source passed **33/33 registered Release suites and 2,929 checks** without changing during the run. This includes **51 application lifecycle/status checks**, **172 theme and Reduce Transparency checks**, **30 export UI and announcement checks**, and **26 update/archive/quarantine configuration checks.** [Full report](../docs/qa/app-store-preflight-2026-09-24/full-run-report.json) has SHA-256 `cd250373061288d29b0b2d076edb198ce5ff0fb3660474d64007cbce08902cdb` and QA fingerprint `b010397bddfe119fe589c1070828d9f437523aba481df60b600c4a5669bf68d8`.

The optimized build passed warnings-as-errors compilation for ARM64 and macOS 14. Its production fingerprint is `3b14ec3991186b55b0550a15ab1b3d92615bfb905dde71cd3f175e56e7a26d45`; the main executable SHA-256 is `cfbf7a5d9250ae4a68d483e227aa28f4fa20b24e648a69c5b52a3a75623116a6`. All **86/86** receipt inputs still matched. A separate optimized Store-only compile omitted `DABIN_DIRECT_UPDATES`, compiled all **61 sources**, linked no non-system dependency, and produced SHA-256 `084f560e7d5b38e517a9e7702d9abea49a83330f2cf71bbc4e7e18d016cfbdb8`.

Fresh QA passed **50/50 release interface renders**, **11/11 privacy checks** with four PNGs and nine policy topics, **39/39 synthetic media checks**, **21/21 static Store checks**, and **21/21 notarized-distribution tests**. A metadata-clean app copy had zero extended attributes, ARM64 executables, only Apple system dependencies, the expected sandbox entitlements, and strict valid ad-hoc signatures. Its Gatekeeper rejection is expected because this local direct build has no Developer ID or Store distribution identity.

Three fictional-data screenshot drafts pass Apple's 1440 × 900 RGB/no-alpha geometry checks. [Evidence and remaining gates](../docs/qa/app-store-preflight-2026-09-24/README.md) · [Screenshot drafts](../docs/app-store/screenshots/1440x900/README.md).

No functional, compile, render, static packaging, quarantine or clean-copy integrity failure remains. Apple Developer Team `8QG4967CSU` is now configured for the Release target. Submission is still blocked by full Xcode, Bundle ID ownership confirmation, Apple signing assets and archive validation. Before upload, the owner must also publish real support contact information, confirm publisher/copyright details, complete App Store Connect metadata and privacy answers, validate the signed archive in Organizer, and test it on macOS 14 and current macOS.

## Local screenshot and document search — local build 0.3.18 (45)

DaBin now builds a private searchable-text index from its own saved screenshots, images, PDFs and supported text documents. Vision recognition, PDF text-layer reading, scanned-page fallback and document decoding all run on this Mac. No recognized content is sent to a website or external AI service. Search keeps the existing date and neighboring-capture layout while showing the matched recognized line inside the clickable card. Detail shows a bounded preview and can copy the complete recognized text; day/week exports and the readable archive include it. Settings reports progress and can rebuild the index without repeatedly restarting active work.

The index uses optional schema-6 fields in the existing JSON payload, so the Core Data model does not migrate. Schemas 1–5 reopen with an empty pending index. One background worker processes immutable managed originals, persists only the active item, retains prior searchable text during rebuild, and is canceled before removal. Images are orientation-corrected and downsampled; PDFs use up to 100 pages with sequential autorelease cleanup; plain/structured text and RTF are limited to 12 MB; stored searchable text is capped at 300,000 characters with visible partial-index feedback. HTML and proprietary office formats stay unsupported because their available import paths do not provide the same local-only guarantee.

Verification on 24 September 2026:

- **27/27 nonwindow optimized Release suites passed**, including **90 dedicated local content-search checks** for schema compatibility, persistence/reopen, exact metadata and original-byte preservation, OCR-only results and snippets, filters/day/week/context, task conversion, serial queueing, cancellation/shutdown/relaunch, removal races, retry policy, local Vision OCR, PDF text and scanned-PDF fallback, JSON/Unicode/RTF decoding, limits, corruption and a source-level no-network boundary. [Run report](build/qa/runs/20260924T095803196549Z/report.json).
- **6/6 live window suites passed** on the unlocked native session: general and Weekly windows, filter resizing, robot drops, Daily paste/drop and compact-header interaction. [Window report](build/qa/runs/20260924T095959764888Z/report.json).
- **10 production-view renders passed** in light and dark appearance. Original-resolution review covered an OCR-only search result, long searchable-text detail, unsupported and empty states, and Settings progress at the shipping 380-point width. [Render manifest](build/qa/screenshots/content-search-renders.json). Reproduce with `./scripts/render_qa.sh --content-search`.
- **20/20 static Store packaging checks passed**, including sandbox entitlements, privacy manifest/policy inclusion, deterministic Xcode inventory and Store/direct-update separation. Signing, notarization and Apple review remain external release gates.
- The optimized **ARM64** app compiled with warnings as errors. Source fingerprint: `f14a65abc463c753dc0160f92ef43b6affa06768dfa3894bced8ce1ea0f54b89`. Installed executable: **6,547,728 bytes**, SHA-256 `5b1d0b239ed8893aa07efd3fe2df59e5e7331dc03ce4d4261c0dfa384c2fe8b0`.
- Build **45** replaced build 44 through the guarded local installer, created a backup, passed strict deep-signature and ARM64 checks, and launched the installed Daily window. The Desktop link still resolves to `~/Applications/DaBin.app`. The 57-file archive was byte-identical immediately before and after installation; opening the app then created the expected updated metadata/readable sidecars for schema 6.

This is a locally installed build, not a new public release. Public release assets remain 0.3.18 (43); browser-downloaded builds still require Developer ID signing and Apple notarization before they can be presented as a direct installer.

## Capture to task — local build 0.3.18 (44)

Any saved capture can become a task from its Detail screen or card context menu in Daily, Weekly, Search and Reminders. Conversion preserves receipt identity, original content type, files/previews, sources, comments, reminders and unsaved drafts. The task flag is persisted with schema 5; earlier schemas still load. Task status, completion, filters and carryover use the flag, while copy/preview/export retain the original content. Converted batch/hour members have individual task cards; summaries keep receipt counts and stay below promoted tasks.

Verification on 24 September 2026:

- **10/10 selected Release suites passed, 847 checks**, including **140 conversion checks**. Coverage includes all eight convertible content types, persistence/reopen, legacy payloads, atomic failures, stale record rejection, draft preservation, every page route, reminders, filters/search/carryover, batch/hour ordering and receipt-based exports. No source changes occurred during the final run. [Run report](build/qa/runs/20260924T092236474989Z/report.json).
- **10 native 2× renders**, with light and dark Detail, Daily and Weekly layouts at compact sizes. Original-resolution inspection confirmed the conversion button and task controls are visible and previews retain their content. [Render manifest](build/qa/screenshots/task-conversion-renders.json). Reproduce with `./scripts/render_qa.sh --task-conversion`.
- Optimized ARM64 build, warnings-as-errors compilation, generated Xcode inventory, plist validation and whitespace checks passed. Installed executable SHA-256: `1acb98c01b32a20cc36f1836a1f42f2810315876a00051deaaabff65e9f35de1`.
- Local build **44** was installed with a backup, verified with strict code signing and an exact executable comparison, and reopened successfully. The Desktop link still points to the installed app. Live accessibility inspection confirmed **Turn into task** on an existing capture’s Detail screen without converting personal content. [Install evidence](build/qa/task-conversion-install.json).

This was focused feature QA, not a new full release cycle or a live VoiceOver audit. Public release assets remain 0.3.18 (43); this local update does not resolve the Developer ID/notarization requirement documented below.

## Visible updates and permanent latest downloads — 0.3.18 (43)

**Direct-install correction:** post-publication testing from a browser/WhatsApp download exposed a missing distribution gate. The ZIP bytes, executable modes, architecture and code seals are correct, but the app and updater are ad-hoc signed and have no Apple notarization ticket. Gatekeeper therefore blocks a quarantined first installation. The existing app's verified in-app update remains functional because it launches its already-installed helper. The repository no longer describes the 0.3.18 standalone ZIP as a working public installer. A replacement requires Developer ID signing and notarization; no valid signing identity is installed on the current build host. [Incident evidence](../docs/qa/0.3.18/direct-install-gatekeeper-failure.md).

DaBin 0.3.18 places a compact **Get updates** card first in Settings. The installed version, update status, **Check for updates**, conditional **Download & install**, progress, and latest GitHub release link are visible in the initial 380 × 430-point window. Direct builds expose the trusted repository's permanent latest-release page before a check; Store builds retain Apple-managed status and omit the GitHub actions.

The exact source passed **30/30 registered optimized Release suites** with no source changes during the run. Software update coverage passed **34 checks**, release configuration passed **21 checks**, and the renderer completed **50 production views**. Original-resolution light and dark Settings inspection found the entire update card visible and unclipped at the shipping width. The static Store source/package preflight passed all **20 checks**.

The ARM64 Release build has source fingerprint `9fc4068359db0ca42297ae4e197aaa69f0268b370cd7c1030fe2d54b144c613d` and executable SHA-256 `096fa1475294e8e782836a72fe8f5e7b3db1e3d563566c7ac72f9c98c86494b1`. The verified update package passed isolated fresh-install, replacement, backup, signature and helper-handoff checks. The manual Apple Silicon package passed its signature and ZIP round trip. Both contain the exact same executable. Release staging produced all seven assets; `DaBin-Latest-Update.zip` and `DaBin-Latest-AppleSilicon.zip` are byte-identical to their versioned packages.

GitHub published v0.3.18 as the latest normal release with all seven expected assets. Fresh anonymous downloads through every bare `/releases/latest/download/` URL matched the verified local files exactly, and the stable-alias workflow succeeded. The installed 0.3.17 app then found, downloaded, verified, backed up, and installed 0.3.18 through its own update UI. The installed executable matches the release build, the first Settings section is **Get updates**, and a follow-up check reports **You’re up to date with DaBin 0.3.18.** All 33 archive files, five originals, preferences, and the Desktop app link remained byte-identical.

[0.3.18 evidence](../docs/qa/0.3.18/README.md) · [Publication](../docs/qa/0.3.18/release-publication.json) · [Installed update](../docs/qa/0.3.18/live-update-v0.3.18.json) · [Full run](../docs/qa/0.3.18/full-run/report.json) · [Release renders](../docs/qa/0.3.18/release-ui-renders.json) · [Build receipt](../docs/qa/0.3.18/build-receipt-v0.3.18.json) · [Package comparison](../docs/qa/0.3.18/package-comparison-v0.3.18.json) · [Stable aliases](../docs/qa/0.3.18/stable-aliases-v0.3.18.json) · [Update manifest](../docs/qa/0.3.18/update-manifest-v0.3.18.json).

## Complete Settings quit and dual GitHub install paths — 0.3.17 (42)

DaBin 0.3.17 adds **Settings → Application → Quit DaBin**. The control uses the standard macOS termination request, retains the existing removal, active-input and unsaved-draft decisions, and then reaches `ApplicationCoordinator.shutdown()` through `applicationWillTerminate`. Focused tests verify the action fires once, Auto Capture is stopped, clipboard polling and screenshot-folder monitoring stop, and later automatic events cannot commit. The local archive and reminders remain intact.

The exact source passed **30/30 registered optimized Release suites**. The lifecycle suite passed **35 checks** and Auto Capture passed **45 checks**. The production renderer completed **50 views**; the Settings bottom state is unclipped at 380 × 430 points in light and dark appearance. The static Store preflight passed all **20 source/package checks**.

The ARM64 Release build has fingerprint `5f2a3ac34abf5ad4e99f71c181daec3e43b511249dd22f13ca4201b6d4f4446d` and executable SHA-256 `dc8b6c54455729dc4b25db74166f110703f304296fa0bc4786cfa7c8d5a389f9`. The verified update package passed isolated fresh-install, replacement, backup, signature and embedded-handoff checks. The separate manual Apple Silicon package passed its signature and ZIP round trip. Both contain the exact same app executable and target `~/Applications/DaBin.app`.

GitHub published v0.3.17 as the latest release. All five anonymously downloaded assets matched the verified local bytes, and the public one-click package independently passed isolated fresh-install, replacement, backup and signature execution. DaBin 0.3.16 then discovered and completed its own public update to **0.3.17 (42)**, created a signed backup, and reported that it was current. All 33 archive files, preferences, originals, imports and both Desktop links remained unchanged. The installed Settings control exposed **Quit DaBin completely** and its stable accessibility identifier; activating it left zero DaBin or updater processes. Finally, the separately published Apple Silicon ZIP was installed directly to `~/Applications`, passed strict signature and ARM64 checks, matched the build receipt, launched Daily, and again preserved the same local state.

[0.3.17 evidence](../docs/qa/0.3.17/README.md) · [Publication](../docs/qa/0.3.17/release-publication.json) · [Public installer](../docs/qa/0.3.17/public-update-installer-v0.3.17.json) · [Installed update](../docs/qa/0.3.17/live-update-v0.3.17.json) · [Complete quit](../docs/qa/0.3.17/live-quit-v0.3.17.json) · [Direct installation](../docs/qa/0.3.17/direct-install-v0.3.17.json) · [Full run](../docs/qa/0.3.17/full-run/report.json) · [Release renders](../docs/qa/0.3.17/release-ui-renders.json) · [Build receipt](../docs/qa/0.3.17/build-receipt-v0.3.17.json) · [Package comparison](../docs/qa/0.3.17/package-comparison-v0.3.17.json) · [Update manifest](../docs/qa/0.3.17/update-manifest-v0.3.17.json).

## Purple Daily/Weekly icon control — 0.3.16 (41)

DaBin 0.3.16 replaces the text segmented Daily/Weekly picker with an 80-point pair of purple `1.calendar` and `7.calendar` buttons. Each mode uses the same 15-point glyph, 40 × 34-point target, 30-point selected/hover circle, press animation, focus ring and 220 ms tooltip as the action and filter icons. The active mode exposes a selected accessibility trait; both buttons retain complete **Daily view** and **Weekly view** labels and stable identifiers. Explicit Daily and Weekly geometry keeps the tooltips aligned while the longer week range changes the first-row layout.

The exact source passed **30/30 registered optimized Release suites**. Header interaction passed **46 checks**, including both ordinary button directions, narrow Daily/Weekly anchors, symbol availability, delayed navigation tooltips and every existing action. Window coverage passed **142 checks on one real display**; Daily/Weekly state, panel transitions, filters, input, archive, updater, privacy and robot suites also passed.

Fresh rendering produced **50 release interface views**. Original-resolution inspection covered populated and empty Daily, the 380-point narrow Weekly board, light and dark appearances, native Retina samples, and **Daily**/**Weekly** tooltip positions. A clean app extracted from the verified package then received a real pointer dwell over Weekly, exposed the `Board view` group and both labeled buttons without adding the visual tooltip to the accessibility tree, switched Daily → Weekly → Daily, and left all 33 archive files and preferences byte-identical.

The optimized ARM64 build has production fingerprint `5f45db94220540928f16778d000e8e6dec2082260b4ca169cdd70a1b37dd4e86`. Its **5,984,832-byte** executable has SHA-256 `100a77fa2f09631fc3903f453e97f5bd8dc124a97fde50b5b59ee147eed0b158`. The verified **3,391,707-byte** update ZIP has SHA-256 `c938b966d6154f28f9c3273c4e0b577646ea7a3be50b120e56777d1085120992`; isolated package QA passed fresh installation, replacement, backup, signature, extraction, exact executable identity and document handoff. Static Store packaging passed **20/20** checks; Store release preflight retains the Apple Team ID and full-Xcode prerequisites.

GitHub published v0.3.16 as the latest release, and unauthenticated downloads of all four assets matched the local files exactly. The installed 0.3.15 app then completed its public self-update to **0.3.16 (41)**. The installed executable matched the release build, both app and updater passed strict deep signature checks, and the update download matched the published ZIP. Live QA selected Weekly and Daily in both directions, observed the delayed Weekly label under a real mouse event, confirmed the three nonempty days remained the only Weekly columns, and received **You’re up to date with DaBin 0.3.16.** All 33 archive files, every preference and the Desktop link remained unchanged; the updater created an exact signed backup of 0.3.15.

[0.3.16 evidence](../docs/qa/0.3.16/README.md) · [Publication](../docs/qa/0.3.16/release-publication.json) · [Installed update](../docs/qa/0.3.16/live-install-v0.3.16.json) · [Live packaged-app check](../docs/qa/0.3.16/local-live-mode-v0.3.16.json) · [Full run](../docs/qa/0.3.16/full-run/report.json) · [Release renders](../docs/qa/0.3.16/release-ui-renders.json) · [Build receipt](../docs/qa/0.3.16/build-receipt-v0.3.16.json) · [Update manifest](../docs/qa/0.3.16/update-manifest-v0.3.16.json).

## Settings tooltip Menu hotfix — 0.3.15 (40)

DaBin 0.3.15 moves Settings pointer tracking from the gear's inner label to the outer native SwiftUI `Menu`, which owns real pointer hit testing. The hover state is still rendered by the shared gear label, preserving the 220 ms delay, short **Settings** text, complete **Settings and options** accessibility name, keyboard-focus cue, activation behavior and menu contents. The other ten action and filter tooltips and the paired **280 × 34-point** rows are unchanged.

This hotfix follows successful publication and in-app installation of 0.3.14. Live pointer QA of that installed build found that Add, Search, Export, Notifications and all six filters showed their labels, while Settings alone did not: the outer `Menu` intercepted hover before the inner label's callback. The issue did not affect opening or navigating the Settings menu.

The exact source passed **30/30 registered optimized Release suites** with no source changes during the final run. The header suite passed **39 checks**, every existing command remained functional, and **46 production-view renders** completed. The exact ARM64 Release app was then launched separately and received a real mouse-moved event over Settings: the short tooltip appeared after dwell, retained **Settings and options** as the accessibility name, stayed out of the accessibility tree itself, and the native menu opened afterward. The 33-file archive remained byte-identical.

The optimized build has production fingerprint `9678a70e2bb9ecc0e0e4a4df9f44d00dcbbe6c5eb3e5094126477e7aa3884192`. Its **5,987,296-byte** executable has SHA-256 `59a9db45185dc6ca8cba91bf82ae960acdceeae1f038bda0c0630a29afb14f8a`. The verified **3,391,579-byte** update ZIP has SHA-256 `b4e93f9d85147fc196b0a5e73038e70f4334003ac405fd5ad5323f7b96457b58`; isolated package QA passed fresh installation, replacement, backup, clean-copy signature checks, extraction, exact executable identity and document handoff. Static Store packaging passed **20/20** checks; Store release preflight retains the Apple Team ID and full-Xcode prerequisites.

Release [v0.3.15](https://github.com/RoeyAsterix/DaBin/releases/tag/v0.3.15) is public and latest. Its four unauthenticated downloads matched the verified ZIP, update manifest, PDF and release notes byte for byte. The installed 0.3.14 app then completed its public in-app update to 0.3.15. The installed executable and package hashes match the release; strict signatures, the verified 0.3.14 backup, all 33 archive files, preferences and the Desktop link passed. A real pointer dwell displayed **Settings**, the visual cue remained outside the accessibility tree, the menu opened, and a follow-up check reported that 0.3.15 is current.

[0.3.15 evidence](../docs/qa/0.3.15/README.md) · [Publication](../docs/qa/0.3.15/release-publication.json) · [Installed update](../docs/qa/0.3.15/live-install-v0.3.15.json) · [Live built-app hover](../docs/qa/0.3.15/local-live-hover-v0.3.15.json) · [Full run](../docs/qa/0.3.15/full-run/report.json) · [Build receipt](../docs/qa/0.3.15/build-receipt-v0.3.15.json) · [Update manifest](../docs/qa/0.3.15/update-manifest-v0.3.15.json).

## Compact icon tooltips — 0.3.14 (39)

DaBin 0.3.14 adds compact custom tooltips to the five primary actions and six content filters. Each short visual label appears after a 220 ms hover delay or on keyboard focus, while the icon keeps its complete accessibility name. Activating a control dismisses the cue, and it clears after pointer and focus leave. The overlay does not alter the matched **280 × 34-point** action and filter row geometry.

The exact source passed **30/30 registered optimized Release suites** with no source changes during the final run. The native header suite passed **39 checks**, including the shared geometry, all eleven concise labels, edge anchors, delayed reveal, cancellation, the keyboard-focus presentation path, activation dismissal and every existing header action. Fresh rendering produced **46 production-view renders**; retained first-action and last-filter views are readable, pointed at the correct row and unclipped in light and dark appearance at 380 points.

The optimized ARM64 direct build is **0.3.14 (39)** with production fingerprint `e39dd3182ad87aeb266805bfb038b432b42f3e4b23b9e3e5a8e76b9fd88891c4`. Its executable is **5,973,664 bytes**, SHA-256 `80fb1e1c39455ad765b313c714b9abe20a3f5e52548e3ad4a10bad697e901f0c`. The verified update ZIP is **3,391,196 bytes**, SHA-256 `38495e16b2b5d1629fccaa152815b6c1c7da2f7800ab370e51267504631a96c2`; isolated package QA passed fresh installation, replacement, backup, clean-copy signature checks, extraction, exact executable identity and document handoff. Static Store packaging passed **20/20** checks. App Store release preflight retains the same two external prerequisites: an Apple Developer Team ID and full Xcode.

Release [v0.3.14](https://github.com/RoeyAsterix/DaBin/releases/tag/v0.3.14) was published successfully and its four unauthenticated assets matched the verified local sources. The installed 0.3.13 app then completed its verified in-app update to 0.3.14; the installed executable matched the release build and all 33 archive files remained byte-identical. Subsequent live pointer QA found that the outer native Settings `Menu` intercepted hover before its inner gear label, so this one visual tooltip did not appear. The other ten tooltips and Settings menu behavior worked. Version 0.3.15 corrects that live-only gap.

[0.3.14 pre-publication evidence](../docs/qa/0.3.14/README.md) · [Publication](../docs/qa/0.3.14/release-publication.json) · [Live installation and pointer QA](../docs/qa/0.3.14/live-install-v0.3.14.json) · [Full optimized run](../docs/qa/0.3.14/full-run/report.json) · [Release renders](../docs/qa/0.3.14/release-ui-renders.json) · [Build receipt](../docs/qa/0.3.14/build-receipt-v0.3.14.json) · [Update manifest](../docs/qa/0.3.14/update-manifest-v0.3.14.json).

## Matched compact icon rows — 0.3.13 (38)

DaBin 0.3.13 gives the primary actions and filters the same **280 × 34-point** row footprint. Every control now uses one 15-point SF Symbol in an 18-point canvas, a 40 × 34-point target and a 30-point circular selected or hover surface. The five primary actions distribute between the same outer edges as the six filters, preserving Add, Search, Export, Notifications and Settings in their existing order while removing the visible row stagger.

The exact optimized source passed **30/30 registered Release suites and 2,706 checks** with no source changes during the final run. The native header suite passed **31 checks**, including the shared-width geometry contract and real interaction at the redistributed action positions. The unlocked two-display regressions passed **214 general window**, **97 Weekly window** and **110 filter-resize** checks.

Fresh rendering produced **42 release interface views**. Retained original-resolution evidence covers empty and populated Daily at 1× and 2×, the 380-point narrow Weekly board and the representative 428-point two-day Weekly board in light and dark appearances. The inspected headers are centered, balanced and unclipped.

The optimized ARM64 direct build is **0.3.13 (38)** with production-source fingerprint `5f15ba6f71e53b59c8e99312c64654f4cab8edc7d6cfa012f87c2cdd9a07fa66`. Its executable is **5,794,496 bytes**, SHA-256 `a85a557812a41c7783bfe411c1a25f1ade6088de9969d0f09f96b5a307455314`. The verified update ZIP is **3,363,483 bytes**, SHA-256 `56f3474526ae6509971f0dec5357de665a719282a88bf1b75c30b57c12cebbbd`. Packaging passed isolated fresh installation, replacement, backup, strict clean-copy signature validation, extraction, manifest round trip, exact executable identity and the sandbox-compatible document handoff.

The one-page A4 PDF guide is unchanged and byte-identical at **299,779 bytes**, SHA-256 `61c0a585b5a978a317ae9b2f133401e587027d57e9aaded4871ac5e0f9d36291`. Static Store packaging passed **20/20** checks. App Store release preflight retains two external prerequisites: an Apple Developer Team ID and full Xcode.

The public GitHub release is live and marked latest. Its page and four assets returned HTTP 200 without authentication, and the downloaded ZIP, manifest, PDF guide and release notes were byte-identical to their recorded local sources. The installed 0.3.12 app then downloaded that public package and updated itself to 0.3.13 through Settings. The installed executable matches the verified production build; strict signatures, all 33 archive files, preferences, Desktop link and the verified 0.3.12 backup passed post-install checks. Live inspection confirmed the complete primary-action and filter order, accessible controls and preserved appearance/capture settings.

[0.3.13 evidence index](../docs/qa/0.3.13/README.md) · [Publication](../docs/qa/0.3.13/release-publication.json) · [Live installation](../docs/qa/0.3.13/live-install-v0.3.13.json) · [Full optimized run](../docs/qa/0.3.13/full-run/report.json) · [Release renders](../docs/qa/0.3.13/release-ui-renders.json) · [Build receipt](../docs/qa/0.3.13/build-receipt-v0.3.13.json) · [Update manifest](../docs/qa/0.3.13/update-manifest-v0.3.13.json) · [Static Store preflight](../docs/qa/0.3.13/app-store-preflight-static-v0.3.13.log) · [Release preflight](../docs/qa/0.3.13/app-store-preflight-release-v0.3.13.log).

## Weekly scoped Search and downloads — 0.3.12 (37)

DaBin 0.3.12 adds two explicit Search choices in Weekly: **Search Day** for a date selected from the displayed seven-day range and **Search Week** for the complete fixed range. Scoped Search keeps the active type filter, limits matches before adding the established immediate same-day context, labels the chosen scope and returns Back to Weekly. The date picker includes empty dates whose Weekly columns are hidden.

Weekly export now offers **Copy Day**, **Download Day**, **Copy Week** and **Download Week**. Day and week copy/download pairs share their exact deterministic UTF-8 documents. Export reads immutable stored capture days in chronological order, ignores active content filters, does not repeat task carryover projections, disables empty scopes independently and uses scope-specific success or failure feedback. The week filename is `DaBin-Week-YYYY-MM-DD-to-YYYY-MM-DD.txt`.

The exact optimized source passed **30/30 registered Release suites and 2,704 checks** with no source changes during the final run. Feature coverage includes **207 Domain**, **36 day/week export**, **28 export UI**, **138 Weekly state** and **29 native header interaction** checks. The unlocked two-display regressions passed **214 general window**, **97 Weekly window**, **110 filter resize**, **110 robot/drop** and **138 Daily capture** checks.

Fresh rendering produced **42 release interface views** and **62 broader native interface views**. Retained original-resolution evidence covers both Weekly action popovers at native Retina density, Search Day and Search Week results, the 380-point narrow Weekly board and the 428-point two-day board in light and dark appearances.

The optimized ARM64 direct build is **0.3.12 (37)** with production-source fingerprint `8bd0134c782ddbc2ee6989fe949e2c153acd71dad2f595fc8d7ddfe9e781ce30`. Its executable is **5,789,296 bytes**, SHA-256 `39fa0d88bf3a36bffbbe843e73f21e2ed6d398d7c5e312642203334b6f2692a2`. The verified update ZIP is **3,362,970 bytes**, SHA-256 `9c4956eb8c9a8273c94b1b6e8e00f48114fc202da28dccc31d5caf62410b0b1b`. Packaging passed isolated fresh installation, replacement, backup, strict clean-copy signature validation, extraction, manifest round trip, exact executable identity and the sandbox-compatible document handoff.

The one-page A4 PDF guide is unchanged and byte-identical at **299,779 bytes**, SHA-256 `61c0a585b5a978a317ae9b2f133401e587027d57e9aaded4871ac5e0f9d36291`. Static Store packaging passed **20/20** checks. App Store release preflight retains two external prerequisites: an Apple Developer Team ID and full Xcode.

The public GitHub release is live and marked latest. Its page and four assets returned HTTP 200 without authentication, and the downloaded ZIP, manifest, PDF guide and release notes were byte-identical to their verified local sources. The installed 0.3.11 app then downloaded that public package and updated itself to 0.3.12 through Settings. The installed executable matches the verified production build; strict signatures, the 29-file archive, preferences, Desktop link and verified 0.3.11 backup all passed post-install checks. Live inspection confirmed both Weekly scope menus and their independently enabled day/week actions.

[0.3.12 evidence index](../docs/qa/0.3.12/README.md) · [Publication](../docs/qa/0.3.12/release-publication.json) · [Live installation](../docs/qa/0.3.12/live-install-v0.3.12.json) · [Full optimized run](../docs/qa/0.3.12/full-run/report.json) · [Release renders](../docs/qa/0.3.12/release-ui-renders.json) · [Native renders](../docs/qa/0.3.12/native-view-renders.json) · [Build receipt](../docs/qa/0.3.12/build-receipt-v0.3.12.json) · [Update manifest](../docs/qa/0.3.12/update-manifest-v0.3.12.json) · [Static Store preflight](../docs/qa/0.3.12/app-store-preflight-static-v0.3.12.log) · [Release preflight](../docs/qa/0.3.12/app-store-preflight-release-v0.3.12.log).

## Playful camera-island capture confirmation — 0.3.11 (36)

DaBin 0.3.11 rebuilds the successful Auto Capture confirmation as a complete native camera-island performance. The robot peeks toward the capture, emerges from behind the physical island, performs one celebration and retreats fully behind the edge. Twelve reactions cover a wink, victory dance, double bounce, camera flash, card catch, clipboard hug, dizzy spin, wobbly salute, Saved stamp, confetti sneeze, screen high-five and sneak-and-grab. A shuffled deck excludes the previous three reactions; bounded gaze, timing and entrance variation keeps later performances alive without changing their 1.8–2.6 second budget.

Rapid captures reuse the active popup and update one `×N` badge without restarting or stacking robots. The panel cannot activate, become key, receive clicks or appear in screenshots. A built-in primary display attaches it to the camera island reported by macOS; a built-in display without an island uses the safe top center, and an external primary display uses the safe top right. The celebration starts only through the successful-save callback after durable archive work finishes. Partial and failed saves retain error feedback and do not celebrate. Reduce Motion replaces travel and spring effects with a static cropped peek, success checkmark and gentle 0.74-second fade. No audio was added.

The exact optimized source passed **30/30 registered Release suites and 2,559 checks** with no source changes during the final run. This includes **489 celebration-plan checks**, **36 presenter checks**, **41 Auto Capture service checks** and the complete existing storage, privacy, input, task, export, reminder, weekly, filter, window and update coverage.

Native robot QA passed **42 Retina renders**: all 12 celebration peaks on light and dark backgrounds, anticipation/entrance/reaction/exit phases, Reduce Motion confirmations and full production island popups with a rapid-capture `×3` badge. All 12 reactions produced distinct rasters. Active motion changed pixels, while Reduce Motion and hidden cleanup probes remained still. Fresh rendering also passed **34 release interface views** and **62 broader native interface views**. Original-resolution review covered the complete light/dark popup, reaction and phase contact sheets, reduced-motion checkmarks, and representative Daily and Weekly views.

The optimized ARM64 direct build is **0.3.11 (36)** with source fingerprint `397ec7f2133b857114262ca2a12020ff643f5fc983411d30bf1b152bb0fc8a22` and executable SHA-256 `0c735ddde9ef87c4a0ff464f0fd8dd6b2c967de582420c70ec52b3dafa6b4ad2`. The verified update ZIP is **3,314,777 bytes**, SHA-256 `81a691c6e5f9cfbfe82afe95f151a795b3e2737e678d4a01d8263ae4ccfc02ec`. Packaging passed isolated fresh installation, replacement, backup, strict clean-copy signature validation, extraction, manifest round trip, exact executable identity and the sandbox-compatible document handoff.

The one-page A4 PDF guide is unchanged and byte-identical at **299,779 bytes**, SHA-256 `61c0a585b5a978a317ae9b2f133401e587027d57e9aaded4871ac5e0f9d36291`. Static Store packaging passed **20/20** checks. App Store release preflight retains two external prerequisites: an Apple Developer Team ID and full Xcode.

Release [v0.3.11](https://github.com/RoeyAsterix/DaBin/releases/tag/v0.3.11) is public and latest. Unauthenticated requests returned HTTP 200 for all four assets and the latest manifest; every downloaded asset was byte-identical to its verified local source.

The installed 0.3.10 app discovered, downloaded and installed the public 0.3.11 package through its own verified updater. The installed app, embedded helper and exact 0.3.10 backup pass strict signature checks. All **29 archive files** and the preferences file remain byte-identical, the Desktop link remains valid, and one ARM64 process is running. Live Settings inspection confirmed 0.3.11 (36), Auto Capture remains off, the existing Purple/dark/100%-opacity/camera-island preferences remain visible, and a follow-up check reports that 0.3.11 is current. DaBin was left on today's Daily view with All selected.

[0.3.11 evidence index](../docs/qa/0.3.11/README.md) · [Publication](../docs/qa/0.3.11/release-publication.json) · [Live installation](../docs/qa/0.3.11/live-install-v0.3.11.json) · [Full optimized run](../docs/qa/0.3.11/full-run/report.json) · [Robot render evidence](../docs/qa/0.3.11/robot-personality-renders.json) · [Release renders](../docs/qa/0.3.11/release-ui-renders.json) · [Native renders](../docs/qa/0.3.11/native-view-renders.json) · [Build receipt](../docs/qa/0.3.11/build-receipt-v0.3.11.json) · [Update manifest](../docs/qa/0.3.11/update-manifest-v0.3.11.json) · [Static Store preflight](../docs/qa/0.3.11/app-store-preflight-static-v0.3.11.log) · [Release preflight](../docs/qa/0.3.11/app-store-preflight-release-v0.3.11.log).

## Copy/paste Text filter — 0.3.10 (35)

DaBin 0.3.10 adds a dedicated Text filter immediately before Links. It includes only plain-text captures, whether copied, pasted or dragged, and excludes links, tasks and document files. The existing purple aligned-text symbol gives the icon a familiar visual match with text cards. Its tooltip and accessible name read **Copy/paste text**. Daily, contextual Search, Weekly and automatic hourly summaries use the same rule, while Weekly continues to keep every date with any recorded activity visible.

The exact optimized source passed **29/29 registered Release suites and 2,059 checks** with no source changes during the final run. New coverage verifies the exact six-filter order, text-only classification, contextual Search neighbors, hourly summary membership, full/sparse/empty Weekly behavior and native 380-point hit targets. All existing capture, task, export, reminder, Auto Capture, drag/paste, resizing and update suites remain passing.

Fresh rendering passed **34 release interface views** and **62 broader native interface views**. Original-resolution inspection covered the six centered icons in light and dark Daily at 380 points and Retina density, the selected Text state, the 428-point two-day Weekly view, and a 380-point constrained Weekly view. Text is immediately left of Links, every control remains evenly spaced, and the row neither clips nor wraps.

The optimized ARM64 direct build is **0.3.10 (35)** with source fingerprint `9d3a0f2ab06e2252760581e951bcf5fb8a0c35d15f7d9e9421a4c543047b2f8e` and executable SHA-256 `d2513dcb124068bf095d77118b9e6f3179c2ec9a7b3af04d32de0dad818c390b`. The verified update ZIP is **3,279,679 bytes**, SHA-256 `e1fa9fb3d741f5b705926cecef3374bab66f1ed65cb443ba033a178f8043b2eb`. Packaging passed isolated fresh installation, replacement, backup, strict clean-copy signature validation, extraction, manifest round trip, exact executable identity and the sandbox-compatible document handoff.

The one-page A4 PDF guide is unchanged and byte-identical at **299,779 bytes**, SHA-256 `61c0a585b5a978a317ae9b2f133401e587027d57e9aaded4871ac5e0f9d36291`. Static Store packaging passed **20/20** checks. App Store release preflight retains two external prerequisites: an Apple Developer Team ID and full Xcode.

Release [v0.3.10](https://github.com/RoeyAsterix/DaBin/releases/tag/v0.3.10) is public and latest. Unauthenticated requests returned HTTP 200 for all four assets and the latest manifest; every downloaded asset was byte-identical to its verified local source.

The installed 0.3.9 app discovered, downloaded and installed the public 0.3.10 package through its own verified updater. The installed app, embedded helper and exact 0.3.9 backup pass strict signature checks. All **29 archive files** and the preferences file remain byte-identical, the Desktop link remains valid, and one ARM64 process is running. Live inspection confirmed the six-filter order and accessible Text label; on 23 September, Text showed one plain-text capture while All showed all four. A follow-up check reports that 0.3.10 is current. DaBin was left on today's Daily view with All selected.

[0.3.10 evidence index](../docs/qa/0.3.10/README.md) · [Publication](../docs/qa/0.3.10/release-publication.json) · [Live installation](../docs/qa/0.3.10/live-install-v0.3.10.json) · [Full optimized run](../docs/qa/0.3.10/full-run/report.json) · [Release renders](../docs/qa/0.3.10/release-ui-renders.json) · [Native renders](../docs/qa/0.3.10/native-view-renders.json) · [Build receipt](../docs/qa/0.3.10/build-receipt-v0.3.10.json) · [Update manifest](../docs/qa/0.3.10/update-manifest-v0.3.10.json) · [Static Store preflight](../docs/qa/0.3.10/app-store-preflight-static-v0.3.10.log) · [Release preflight](../docs/qa/0.3.10/app-store-preflight-release-v0.3.10.log).

## Active-date Weekly view — 0.3.9 (34)

DaBin 0.3.9 keeps the seven-date calendar range for navigation while rendering only dates that contain captures or tasks. Carried and reminder-day tasks count as activity. Filters remain independent of date visibility, so changing a content filter does not rearrange the week. The floating panel now sizes itself from zero through seven active dates; a completely empty range stays at the compact 380 × 290 point size and shows one bored-robot message instead of seven empty columns.

The exact optimized source passed **29/29 registered Release suites and 2,132 checks** with no source changes during the final run. Focused coverage includes **118 Weekly state checks** and **95 native Weekly window checks**. These verify empty and sparse ranges, nonconsecutive dates, carried and reminder-day tasks, filter stability, every active-date width, both unfolding directions, screen clamping, range navigation, detail return and compact restoration.

Fresh rendering passed **34 production interface views** and **6 focused compact empty Daily/Weekly views**. Original-resolution inspection covered 380 × 290 point empty weeks and 428-point two-day weeks in light and dark appearances, plus a 380-point constrained sparse-week layout. Empty dates have no date heading or card, remaining dates retain chronological order, and the header remains fully usable.

The optimized ARM64 direct build is **0.3.9 (34)** with source fingerprint `07a81ba16f933d992e95ca80d105409375557e6495d05bebaa53787834025d84` and executable SHA-256 `afcc90d51fce5e5768247ac8606acfe32184e4d5b4537feefe6fe7a0ef8fdc01`. The verified update ZIP is **3,279,344 bytes**, SHA-256 `e653928f65287cbb48ada20316d90cfab169483b0b7074317fb50fd0909890e6`. Packaging passed isolated fresh installation, replacement, backup, strict clean-copy signature validation, extraction, manifest round trip, exact executable identity and the sandbox-compatible document handoff.

Static Store packaging passed **20/20** checks. App Store release preflight retains two external prerequisites: an Apple Developer Team ID and full Xcode.

Release [v0.3.9](https://github.com/RoeyAsterix/DaBin/releases/tag/v0.3.9) is public and latest. Unauthenticated requests returned HTTP 200 for the repository, release, all four assets and latest manifest; every downloaded asset was byte-identical to its verified local source.

The installed 0.3.8 app discovered, downloaded and installed the public 0.3.9 package through its own verified updater. The installed app and helper pass strict signature checks, the exact prior 0.3.8 app is backed up, the Desktop link remains valid, one ARM64 process is running, and a subsequent check reports that 0.3.9 is current. All **29 archive files** and the preferences file remain byte-identical.

Live Weekly verification used the existing archive without editing it. In the 18–24 September range, only Tuesday 22 and Wednesday 23 rendered, the five empty dates were absent, the footer read **2 active days**, and the panel measured **428 × 560** points. The empty 11–17 September range rendered no date headings, showed the single bored-robot empty state, and measured **380 × 290** points. DaBin was left on the current two-day Weekly view.

[0.3.9 evidence index](../docs/qa/0.3.9/README.md) · [Publication](../docs/qa/0.3.9/release-publication.json) · [Live installation](../docs/qa/0.3.9/live-install-v0.3.9.json) · [Full optimized run](../docs/qa/0.3.9/full-run/report.json) · [Release renders](../docs/qa/0.3.9/release-ui-renders.json) · [Empty Weekly renders](../docs/qa/0.3.9/weekly-entry-renders.json) · [Build receipt](../docs/qa/0.3.9/build-receipt-v0.3.9.json) · [Update manifest](../docs/qa/0.3.9/update-manifest-v0.3.9.json) · [Static Store preflight](../docs/qa/0.3.9/app-store-preflight-static-v0.3.9.log) · [Release preflight](../docs/qa/0.3.9/app-store-preflight-release-v0.3.9.log).

## Day Export and compact header — 0.3.8 (33)

DaBin 0.3.8 adds **Export Day** between Search and Notifications in the centered primary-action row. Its anchored action popover exports every stored action for the selected calendar date, independent of the active content filter, in chronological plain text. **Copy Day** and **Export Text File** use the same UTF-8 document; empty days disable both actions, while success, cancellation and failure remain distinct. The export UI and real-window header suites cover presentation state, keyboard shortcuts, Escape dismissal, accessible labels and native placement beneath the icon. Outside-click dismissal uses the native transient popover behavior plus a board-window event monitor and is reserved for the installed-app check.

The Daily and Weekly headers now use three compact rows: logo/date navigation/mode/neutral close control, primary actions, then filters. Add, Search, Export Day, Notifications and the Settings wheel share the existing coloured icon language, hover, pressed and keyboard-focus treatment. The action and filter rows share one center axis, and the narrow 380-point Daily layout retains every control without clipping or the former vertical dead area.

The exact optimized source passed **29/29 registered Release suites and 2,102 checks** with no source changes during the run. Focused coverage includes **24 Day Export checks**, **22 Day Export UI checks** and **18 live header-interaction checks**. Broader regression coverage retained **214 general window checks across two displays**, **78 Weekly window checks**, **110 filter-resize checks**, **110 robot/drop checks** and **138 Daily-capture checks**.

Fresh rendering passed **34 production interface views**. Original-resolution inspection covered compact Daily at 380 points and Weekly at 900 points in light and dark appearances, including native 2× Daily samples. The three-row hierarchy, centered alignment, coloured export/settings actions, neutral close control and narrow-layout fit passed visual review.

The optimized ARM64 direct build is **0.3.8 (33)** with source fingerprint `b286601bf9262b09651661655e03b455a28832cd2996dc25827160af535f648c` and executable SHA-256 `49afd0e82795639d967511bdd74296262e6a169b05ebaf6e6270eb234b10516d`. The verified update ZIP is **3,270,792 bytes**, SHA-256 `d4700284846007251d75f033d4dcfb578bf221c85fb90282a497be9ae150ffef`. Packaging passed isolated fresh installation, replacement, backup, strict clean-copy signature validation, extraction, manifest round trip, exact executable identity and the sandbox-compatible document handoff.

The refreshed one-page A4 guide is **299,779 bytes**, SHA-256 `61c0a585b5a978a317ae9b2f133401e587027d57e9aaded4871ac5e0f9d36291`. Its tracked and output copies are byte-identical and passed one-page geometry, text extraction, boundary and visual inspection.

Static Store packaging passed **20/20** checks. App Store release preflight retains two external prerequisites: an Apple Developer Team ID and full Xcode.

Release [v0.3.8](https://github.com/RoeyAsterix/DaBin/releases/tag/v0.3.8) is public and latest. Unauthenticated requests returned HTTP 200 for the repository, release, all four assets and the latest manifest; every downloaded asset was byte-identical to the verified local release.

The installed 0.3.7 app discovered, downloaded and installed the public 0.3.8 package through its own verified updater. The installed app and embedded helper pass strict signature checks, the exact prior 0.3.7 app is backed up, the Desktop link remains valid, one ARM64 DaBin process is running, and a subsequent check reports that 0.3.8 is current. All **29 archive files** and the preferences file remain byte-identical. Live inspection confirmed the three compact header rows, required action order and accessible names, disabled empty-day export state, physical click-away dismissal, the Settings gear menu and Settings navigation.

[0.3.8 evidence index](../docs/qa/0.3.8/README.md) · [Publication](../docs/qa/0.3.8/release-publication.json) · [Live installation](../docs/qa/0.3.8/live-install-v0.3.8.json) · [Full optimized run](../docs/qa/0.3.8/full-run/report.json) · [Release renders](../docs/qa/0.3.8/release-ui-renders.json) · [Build receipt](../docs/qa/0.3.8/build-receipt-v0.3.8.json) · [Update manifest](../docs/qa/0.3.8/update-manifest-v0.3.8.json) · [Quick-guide layout check](../docs/qa/0.3.8/quick-guide-layout-check.json) · [Static Store preflight](../docs/qa/0.3.8/app-store-preflight-static-v0.3.8.log) · [Release preflight](../docs/qa/0.3.8/app-store-preflight-release-v0.3.8.log).

## Settings wheel — 0.3.7 (32)

The Daily and Weekly header menu now uses the outline `gearshape` SF Symbol instead of the three-dot ellipsis. Its 13-point size, 30 × 30-point target and muted colour match the adjacent task, search and reminder controls. The menu behavior is unchanged, and its help and accessibility label now read **Settings and options**.

The exact optimized source passed **26/26 registered Release suites and 2,038 checks** with no source changes during the run. This includes application lifecycle and update configuration coverage, **214 general window checks across two displays**, **78 Weekly window checks**, **110 filter-resize checks**, **110 robot/drop checks** and **138 Daily-capture checks**.

Fresh rendering passed **34 production interface views**. Original-resolution inspection covered the compact Daily header at native 2× density and the 900-point Weekly header in light and dark appearances. The wheel remains crisp, evenly spaced and visually aligned with the surrounding outline icons.

The optimized ARM64 direct build is **0.3.7 (32)** with source fingerprint `a2fde0f178bfc50ebc7fa2c03788908b437225dadd8f0c0c3cbb5eec3ac5990a` and executable SHA-256 `e02c499b89cfb5b85e720954843e366739e8eb1616362f2bffaaf7bd3ac499db`. The verified update ZIP is **3,198,381 bytes**, SHA-256 `1a4154cabbc8f8fc9acba9e68a816ef79693f973d9fc21e424e7db2088f5b40a`. Packaging passed isolated fresh install, replacement, backup, signature, extraction, manifest round trip and exact executable identity.

Static Store packaging passed **20/20** checks. App Store release preflight retains two external prerequisites: an Apple Developer Team ID and full Xcode. No Store archive or upload was performed.

Release [v0.3.7](https://github.com/RoeyAsterix/DaBin/releases/tag/v0.3.7) is public and latest. Unauthenticated requests returned HTTP 200 for the repository, release, four assets and latest manifest; every expected asset was byte-identical to the verified local release. The installed 0.3.6 app then discovered, downloaded and installed the public 0.3.7 package through the native updater. The final app and helper pass strict signature checks, one ARM64 DaBin process is running, the exact 0.3.6 app is backed up, the Desktop link is intact, and a subsequent update check reports that 0.3.7 is current.

Live inspection confirmed the outline wheel, its **Settings and options** accessibility label, the menu opening, and the Settings command reaching the Settings screen. All **29 existing archive files** and the preferences file remained byte-identical, so the visual-only update required no migration and preserved the existing appearance, link-preview, robot-placement and default-off Auto Capture settings.

[0.3.7 evidence index](../docs/qa/0.3.7/README.md) · [Publication](../docs/qa/0.3.7/release-publication.json) · [Live installation](../docs/qa/0.3.7/live-install-v0.3.7.json) · [Full optimized run](../docs/qa/0.3.7/full-run/report.json) · [Release renders](../docs/qa/0.3.7/release-ui-renders.json) · [Build receipt](../docs/qa/0.3.7/build-receipt-v0.3.7.json) · [Update manifest](../docs/qa/0.3.7/update-manifest-v0.3.7.json) · [Static Store preflight](../docs/qa/0.3.7/app-store-preflight-static-v0.3.7.log).

## Rounded caption cards — 0.3.6 (31)

Every top-level individual caption in Daily, Search and Reminders now uses a lightly filled continuous rounded rectangle with a thin 0.75-point neutral outline. Carried tasks retain their stronger 1-point theme-colour frame. Rows inside expanded automatic-hour actions omit the inner outline because the action container already provides the rounded card boundary. The compact panel-height calculation reserves the new inter-card spacing and enough room for a minimized task's complete rounded edge and controls above the footer.

The exact optimized source passed **26/26 registered Release suites and 2,038 checks** with no source changes during the run. Relevant coverage includes **30 capture-action checks**, **110 filter-resize checks**, **138 Daily-capture checks**, **214 general window checks across two displays**, Weekly window/state coverage, and the unchanged storage, input, Auto Capture and update suites.

Fresh rendering passed **34 production interface views**. Original-resolution inspection covered ordinary framed captions, carried tasks, minimized cards and expanded automatic actions in light and dark appearances. Dedicated native 2× Search renders confirm the 0.75-point outline stays continuous and legible at Retina density without clipping content or creating a duplicate frame inside hourly actions.

The optimized ARM64 direct build is **0.3.6 (31)** with source fingerprint `783f074b0a0c5ba52378ffc1ad07aeb69228864d05f03b23e77119c5a4084e3c` and executable SHA-256 `054497fee397658bfd54ef76e77440a5320a2c05a426ce725dc890a42a4db2e6`. The verified update ZIP is **3,197,313 bytes**, SHA-256 `1f6f5c49bc6dd6c3466c8d94debc07da776297edcf45c9257fcc8b12f41e5b80`. Packaging passed isolated fresh install, replacement, backup, signature, extraction, manifest round trip and exact executable identity.

Static Store packaging passed **20/20** checks. App Store release preflight retains two external prerequisites: an Apple Developer Team ID and full Xcode. No Store archive or upload was performed.

Release [v0.3.6](https://github.com/RoeyAsterix/DaBin/releases/tag/v0.3.6) is public and latest. Unauthenticated requests returned HTTP 200 for the repository, release, four assets and latest manifest; every expected asset was byte-identical to the verified local release. The installed 0.3.5 app then discovered, downloaded and installed the public 0.3.6 package through the native updater. The final app and helper pass strict signature checks, one ARM64 DaBin process is running, the exact 0.3.5 app is backed up, the Desktop link is intact, and a subsequent update check reports that 0.3.6 is current. Live Daily inspection showed the new thin rounded card frame.

All **29 existing archive files** and the preferences file remained byte-identical. The visual-only update required no archive migration and preserved the existing dark mode, opacity, theme, link-preview, robot-placement and default-off Auto Capture settings.

[0.3.6 evidence index](../docs/qa/0.3.6/README.md) · [Publication](../docs/qa/0.3.6/release-publication.json) · [Live installation](../docs/qa/0.3.6/live-install-v0.3.6.json) · [Full optimized run](../docs/qa/0.3.6/full-run/report.json) · [Release renders](../docs/qa/0.3.6/release-ui-renders.json) · [Build receipt](../docs/qa/0.3.6/build-receipt-v0.3.6.json) · [Update manifest](../docs/qa/0.3.6/update-manifest-v0.3.6.json) · [Static Store preflight](../docs/qa/0.3.6/app-store-preflight-static-v0.3.6.log).

## Auto Capture — 0.3.5 (30)

DaBin 0.3.5 adds the default-off **Auto Capture** setting under Settings → Capture. It monitors only future clipboard changes and new images in a user-authorized screenshot folder, retains native Finder transfer grants for copied files, stores best-effort source-application metadata, excludes DaBin and common password managers by default, and stops pending work immediately when paused or disabled. Automatic links never request website previews. The first-enable explanation describes local-only storage and the editable exclusions list.

The fourth successfully recorded automatic action in a fixed local clock hour becomes one expandable Daily summary. A stable outer identity preserves the feed anchor across expand/collapse, the count updates from durable records, previous-day summaries include their date, and the minus control has the exact accessibility label **Collapse actions**. Successful complete actions alone trigger the reused, click-through robot panel on the hardware primary display; partial and failed actions do not. The panel stays inside safe display geometry, does not become key or main, is excluded from screen capture, combines burst counts and follows Reduce Motion.

The exact optimized source passed **26/26 registered Release suites and 2,038 checks**. Focused coverage includes **41 Auto Capture service checks**, **116 clipboard/file intake checks**, **25 hourly-grouping checks**, **25 confirmation-presenter checks**, **105 weekly-state checks**, **214 general window checks across two real displays**, **110 filter-resize checks**, **110 robot/drop checks** and **138 Daily-capture checks**. Tests verify default-off state, no startup import, immediate Pause/Off cancellation, missing/revoked folder access, excluded-app transitions, activity-time screenshot attribution, opposite-channel image deduplication, full file-write/decode settling, PDF exclusion, Finder sandbox-grant retention, multi-file grouping and success-only confirmation.

Fresh rendering passed **32 production board views**. Original-resolution review covered Auto Capture Settings and collapsed/expanded hourly groups in light and dark appearances, including native 2× Settings samples. The refreshed one-page A4 guide passed extraction, bounds and visual checks; its tracked, packaged and standalone copies are byte-identical.

The optimized ARM64 direct build is **0.3.5 (30)** with source fingerprint `098cfbd3fcc749bce73265e644f92aa48000f789da501b21590eb148d57f7f72` and executable SHA-256 `70ffc44111382fbf9cf63a4e2a22383783681b45e61d8e63dc320f0a2b1230a9`. The verified update ZIP is **3,197,682 bytes**, SHA-256 `9b283809330946d3ff58faeab30258502e6478717f80c6c417c36d1fcdfbd5cd`. Packaging passed isolated fresh install, replacement, backup, signature, extraction, manifest round trip, exact executable identity and the sandbox-compatible document handoff.

Static Store packaging passed **20/20** checks. App Store release preflight retains two external prerequisites: an Apple Developer Team ID and full Xcode. The selected screenshot-folder monitor treats each new image in that folder as a screenshot, so the UI and guide recommend a dedicated screenshot folder; source attribution remains best effort. No Store archive or upload was performed.

Release [v0.3.5](https://github.com/RoeyAsterix/DaBin/releases/tag/v0.3.5) is public and latest. Unauthenticated requests returned HTTP 200 for the repository, release, four assets and latest manifest; every expected asset was byte-identical to the verified local release. The installed 0.3.4 app then discovered, downloaded and installed the public 0.3.5 package through the native updater. The final app and helper pass strict signature checks, one ARM64 DaBin process is running, the exact 0.3.4 app is backed up, the Desktop link is intact, and a subsequent update check reports that 0.3.5 is current. Live Settings verification shows the exact Auto Capture description with the switch off and the default-exclusion explanation.

All eight existing user payload files remained byte-identical. First launch deterministically regenerated 21 generated sidecars for seven captures to add schema-4 capture-origin metadata. Removing the new manual-origin field and Markdown line reconstructed all prior JSON and Markdown hashes exactly; no user payload or capture ID changed. Existing visible appearance, link-preview and robot-placement preferences were also preserved, while the new Auto Capture status was persisted as disabled.

[0.3.5 evidence index](../docs/qa/0.3.5/README.md) · [Publication](../docs/qa/0.3.5/release-publication.json) · [Live installation](../docs/qa/0.3.5/live-install-v0.3.5.json) · [Full optimized run](../docs/qa/0.3.5/full-run/report.json) · [Release renders](../docs/qa/0.3.5/release-ui-renders.json) · [Build receipt](../docs/qa/0.3.5/build-receipt-v0.3.5.json) · [Update manifest](../docs/qa/0.3.5/update-manifest-v0.3.5.json) · [Static Store preflight](../docs/qa/0.3.5/app-store-preflight-static-v0.3.5.log).

## Daily / Weekly toggle and sandboxed updater — 0.3.4 (29)

DaBin 0.3.4 carries forward the compact native **Daily / Weekly** segmented control and supersedes 0.3.3. Daily → Weekly opens seven days ending on the selected date. Weekly → Daily preserves the selected date, type filter, Daily scroll target and unsaved drafts. The centered date, weekly day headings, Back navigation, directional panel transition and Reduce Motion behavior remain available.

Live installation QA for 0.3.3 exposed that macOS ignores `NSWorkspace.OpenConfiguration.arguments` from a sandboxed caller. The failure happened before replacement and left the installed app and archive unchanged. The 0.3.4 app now opens a private, one-use `.dabinupdate` document with its helper. The handoff constrains the verified ZIP to DaBin's own Updates directory and validates its schema, owner, permissions, name, location and SHA-256. The helper independently rechecks the ZIP, extracted layout, ARM64 app and signature before confirmation. Exact LaunchServices document delivery passed package QA against the extracted release helper.

The final optimized source passed **23/23 registered suites and 1,932 checks**. Update coverage increased to **29 service checks** and **12 channel/configuration checks**; weekly coverage retained **103 state checks**, **78 live window checks**, **110 filter-resize checks** and **214 general window checks across two real displays**. Fresh release rendering passed **28 production board views**, **10 direct native robot artifacts** and **8 empty Daily/Weekly views** in light and dark appearances. Original-resolution inspection covered Daily at 380 points and Weekly at 800, 900 and 1,440 points without selector, date, range or navigation overlap.

The optimized ARM64 direct build is **0.3.4 (29)** with source fingerprint `52798f6254f2b08f47049508e1a924848adf474f0e29af5c01be74ab30b80152` and executable SHA-256 `fbe81f1c063795112596e43a4ddcb7d187d51903a8d87d3177f15c2ddd66ea99`. The verified update ZIP is **2,984,144 bytes**, SHA-256 `6945e85bc95709771b3077bbadbab2af9f2d16a43aa4a8d25ab9ebf66192fa40`. Packaging passed isolated fresh install, replacement, backup, signature, extraction, manifest round trip and the sandbox-compatible document handoff. The included one-page guide remains byte-identical to the visually approved repository PDF.

The patched 0.3.3 bridge was installed over 0.3.2 to enable a true in-app rehearsal. It retained the Desktop link, produced one running DaBin process, and left all **29 archive files** byte-for-byte unchanged. Static Store packaging passed **20/20** checks. App Store release preflight retains two external prerequisites: an Apple Developer Team ID and full Xcode. No Store archive or upload was performed.

Release [v0.3.4](https://github.com/RoeyAsterix/DaBin/releases/tag/v0.3.4) is public and latest. Independent unauthenticated requests returned HTTP 200 for the repository, release, four assets and latest manifest; every expected asset was byte-identical to the verified local release. The installed 0.3.3 bridge then found, downloaded and installed the public 0.3.4 package through the native document handoff. The final app and helper pass strict signature checks, one DaBin process is running, the exact 0.3.3 bridge is backed up, preferences and the Desktop link remain intact, no handoff file remains, and all 29 archive files are still byte-for-byte unchanged. Live Daily → Weekly → Daily interaction and the final “up to date” state passed.

[0.3.4 evidence index](../docs/qa/0.3.4/README.md) · [Publication](../docs/qa/0.3.4/release-publication.json) · [Live installation](../docs/qa/0.3.4/live-install-v0.3.4.json) · [Full optimized run](../docs/qa/0.3.4/full-run/report.json) · [Release renders](../docs/qa/0.3.4/release-ui-renders.json) · [Empty Daily/Weekly renders](../docs/qa/0.3.4/weekly-entry-renders.json) · [Build receipt](../docs/qa/0.3.4/build-receipt-v0.3.4.json) · [Update manifest](../docs/qa/0.3.4/update-manifest-v0.3.4.json).

## Daily / Weekly toggle — 0.3.3 (28)

DaBin 0.3.3 replaces the separate Today and This Week actions with one native segmented control labeled **Daily** and **Weekly**. Daily → Weekly opens seven days ending on the selected date. Weekly → Daily changes only the presentation route, preserving the selected date, type filter, Daily scroll target and unsaved drafts. The centered date, weekly day headings, Back navigation, directional panel transition and Reduce Motion behavior remain available.

The final optimized source passed **23/23 registered suites and 1,923 checks**. The updated weekly coverage includes **103 state checks**, **78 live window checks**, **110 filter-resize checks** and **214 general window checks across two real displays**. The release renderer passed **28 production board views**, **10 direct native robot artifacts** and **8 additional empty Daily/Weekly views**. Original-resolution inspection covered Daily at 380 points and Weekly at 800, 900 and 1,440 points in light and dark appearances; the toggle labels, selected state, centered date/range and navigation remained readable without overlap.

The optimized ARM64 direct build is **0.3.3 (28)** with source fingerprint `5e265bbda90bc9f4f7d82e5e2fb1a4cbb4134e61ab719abc7f7bd7379a9a3af9` and executable SHA-256 `23bac4cf61a4f960198edc1e04fd41490aef843c99dce9ac0a69018dfe677411`. The verified update ZIP is **2,942,317 bytes**, SHA-256 `36048bd1248c2cfd2593ef2282c121cf2e4d76edbb1a9f3ab7349def6599ce23`. Packaging passed isolated fresh install, replacement, backup, signature, extraction and downloaded-package checks. Its one-page A4 guide passed text extraction, bounds checks and full-page visual inspection; the bundled and repository copies are byte-identical.

Static Store packaging passed **20/20** checks. App Store release preflight retains the same two external prerequisites: an Apple Developer Team ID and full Xcode. No archive or Store upload was performed.

[0.3.3 evidence index](../docs/qa/0.3.3/README.md) · [Full optimized run](../docs/qa/0.3.3/full-run/report.json) · [Release renders](../docs/qa/0.3.3/release-ui-renders.json) · [Empty Daily/Weekly renders](../docs/qa/0.3.3/weekly-entry-renders.json) · [Build receipt](../docs/qa/0.3.3/build-receipt-v0.3.3.json) · [Update manifest](../docs/qa/0.3.3/update-manifest-v0.3.3.json).

## Updater handoff hotfix — 0.3.2 (27)

DaBin 0.3.2 preserves the complete camera-island placement and robot-personality work from 0.3.1 and fixes the direct updater handoff. A live update rehearsal from the installed 0.3.0 app exposed that LaunchServices could reuse an existing updater-helper instance and omit the verified ZIP path and SHA-256 command-line arguments. The failure occurred before confirmation or replacement. Setting `NSWorkspace.OpenConfiguration.createsNewApplicationInstance` to `true` made the exact package arguments appear in the helper process and produced the correct native confirmation for 0.3.1; that rehearsal was cancelled before installation. The helper now also includes the underlying localized error in its failure alert.

The final optimized 0.3.2 source passed **23/23 registered suites and 1,917 checks**. Separate local PDF, RTF and H.264 processing passed **39/39**, for **1,956 automated checks**. Update coverage includes **21 service checks** and **11 channel/configuration checks**, including the fresh-instance requirement and argument preservation. The release renderer passed **28 production board views** and **10 direct native 2× robot artifacts**. Its timed digest samples changed 45,620 raster bytes; Reduce Motion and hidden-character cleanup remained visually stable with no background animation work.

The optimized ARM64 direct build is **0.3.2 (27)** with source fingerprint `9cfa700e92720b2beda2c67e972c625f4ee5bb2d14ac01bca5ede19f4ea4c1e3` and executable SHA-256 `f95a3805ea5bf28f63afb529571a09546ce855e5ae1fa2b7ea78e19f87bfa00f`. The verified update ZIP is **2,940,064 bytes**, SHA-256 `6ced075743d2af5497d94711071d34fed85b3fc6a36bc7f7c9699281e22131a3`; its bundled PDF is byte-identical to the standalone guide. Packaging exercised the exact helper through isolated fresh install, replacement, backup, extracted-package verification and embedded-helper download modes.

Release [v0.3.2](https://github.com/RoeyAsterix/DaBin/releases/tag/v0.3.2) is public and latest. Independent unauthenticated requests returned HTTP 200 for the repository, release, manifest, ZIP, guide and release notes; every downloaded asset matched the local release bytes. The verified helper installed 0.3.2 over 0.3.0, preserved a strictly valid backup, retained the Desktop link and camera-island preference, and left the logical capture records and every capture payload byte unchanged. The installed app reports “You’re up to date with DaBin 0.3.2.”

The installed robot was also exercised live at the built-in camera island. Its 72 × 88-point window appeared at Quartz coordinates x 3279, y 36, centered below the reported 185-point gap. Left/right pointer samples changed 257 decoded raster bytes, and moving away removed the window after the retreat interval.

Static Store packaging passed **20/20** checks. App Store release preflight retains the same two environment/owner blockers: an Apple Developer Team ID and full Xcode. The direct build is locally ad-hoc signed for this Mac; general distribution still needs Developer ID signing and notarization.

[0.3.2 evidence index](../docs/qa/0.3.2/README.md) · [Publication and installation](../docs/qa/0.3.2/release-publication.json) · [Live updater handoff](../docs/qa/0.3.2/updater-handoff-live.json) · [Live camera-island check](../docs/qa/0.3.2/live-camera-island-v0.3.2.json) · [Full optimized run](../docs/qa/0.3.2/full-run/report.json) · [Media integration](../docs/qa/0.3.2/media-integration-v0.3.2.log) · [Release renders](../docs/qa/0.3.2/release-ui-renders.json) · [Robot personality QA](../docs/qa/0.3.2/robot-personality-renders.json) · [Build receipt](../docs/qa/0.3.2/build-receipt-v0.3.2.json) · [Update manifest](../docs/qa/0.3.2/update-manifest-v0.3.2.json).

## Camera-island home and robot personality — 0.3.1 (26)

Settings now offers **Screen corners** and **Below camera island** under **Your quiet corner**. The second mode derives the physical cutout from `NSScreen.safeAreaInsets` and the two auxiliary top regions instead of using a model list or display name. On the built-in screen used for live verification, macOS reported a 32-point top safe area and a 185-point center gap; the 72 × 88-point robot appeared centered directly below it. The external display reported no cutout geometry and retained corner reveal under the same preference. Changing the setting hid the previous target cleanly, and moving the pointer away stopped the character and removed its window.

The transient robot is now a native layered character with independent shell, lid, face, eyes, mouth, arms, intake card and shadow. It springs in from the selected edge, follows the pointer, waves on first hover, opens for an accepted drag, chews while saving, celebrates success, shrugs for a partial save and tilts after failure. Quiet idle blinks, glances and shrugs run only while visible. The macOS Reduce Motion setting preserves instant expressions while removing travel, repeated and keyframed movement.

The exact optimized source passed **23/23 registered suites and 1,916 checks**. New coverage includes **170 preference checks**, **214 window checks across both attached displays**, **110 robot/drop checks** and **40 motion-state checks**. It exercises real safe-area geometry, synthetic positive/negative display coordinates, no-island fallback, live preference changes, reveal priority, drag/save/result priority, all three entrance directions, pointer clamping, ambient cancellation and Reduce Motion. Separate local PDF, RTF and H.264 processing passed **39/39** checks, for **1,955 automated checks** in the release cycle.

The release renderer passed **28 production board views** plus **10 direct native 2× robot artifacts**. The seven settled personality states have distinct rasters. Two live digest samples changed 45,590 raster bytes as the card entered and the robot blinked; Reduce Motion changed zero bytes over half a second, and a stopped hidden robot changed zero bytes over 0.4 seconds. Light and dark Settings-bottom renders show the complete Robot home control at the compact 380 × 430-point board size. The one-page A4 guide passed extraction, bounds checks and full-page visual inspection.

The optimized ARM64 direct build is **0.3.1 (26)** with source fingerprint `7a7bd9aafd0c3b4c3f96bb964dd7e45cf5d472a504d33b6603d950e360e17c0c` and executable SHA-256 `eb77529d11036b42264e1f29612940fa4a5ca04a37f55032dbf812fac803b5a5`. The verified update ZIP is **2,939,852 bytes**, SHA-256 `bc2d8893e38cfd0c1a9cae0889bef3b6400a4a9e3b88ac705631391fd8975c31`; its PDF is byte-identical to the standalone guide. Packaging exercised the exact helper through isolated fresh install, replacement, backup and downloaded-package modes.

Static Store packaging passed **20/20** checks. App Store release preflight retains **two environment/owner blockers**: the Apple Developer Team ID and full Xcode. Store distribution signing, archive validation, App Store Connect metadata and Apple review remain external. The local direct build is ad-hoc signed for this Mac; distribution to other Macs still needs Developer ID signing and notarization.

[Full optimized run](../docs/qa/0.3.1/full-run/report.json) · [Media integration](../docs/qa/0.3.1/media-integration-v0.3.1.log) · [Release renders](../docs/qa/0.3.1/release-ui-renders.json) · [Robot personality QA](../docs/qa/0.3.1/robot-personality-renders.json) · [Live camera-island check](../docs/qa/0.3.1/live-camera-island-v0.3.1.json) · [Static Store preflight](../docs/qa/0.3.1/app-store-preflight-static-v0.3.1.log) · [Release preflight](../docs/qa/0.3.1/app-store-preflight-release-v0.3.1.log).

## GitHub update channel — 0.3.0 (25)

The complete source and documentation are published at [github.com/RoeyAsterix/DaBin](https://github.com/RoeyAsterix/DaBin). Release [v0.3.0](https://github.com/RoeyAsterix/DaBin/releases/tag/v0.3.0) contains the verified update ZIP, public update manifest and one-page PDF guide. Independent unauthenticated checks returned HTTP 200 for the repository, release, manifest, ZIP and PDF; the downloaded ZIP size and SHA-256 matched the manifest exactly. DaBin 0.3.0 (25) is installed at `~/Applications/DaBin.app`, the previous app is preserved, the Desktop shortcut is valid, and the in-app live check reports “You’re up to date with DaBin 0.3.0.” The capture archive was not modified.

DaBin now has a user-initiated direct update flow in **Settings → Software updates** and the native app menu. The app reads only the fixed `RoeyAsterix/DaBin` GitHub Release manifest, follows HTTPS redirects only to GitHub release hosts, validates the manifest schema, bundle, numeric version/build, Apple Silicon and macOS requirements, exact release path, byte count and SHA-256, then opens its embedded signed helper. The helper independently rechecks the ZIP checksum, rejects symbolic links and unexpected layouts, validates the ARM64 Release app and strict signature, asks before updating, preserves a verified backup, rolls back on failure and leaves the capture archive untouched. It never checks or downloads silently.

The generated Xcode Store configuration does not define `DABIN_DIRECT_UPDATES`, contains no direct feed key and does not embed the helper. Its Settings screen reports that updates are delivered through the Mac App Store. The standalone builder alone enables the GitHub channel. The current ad-hoc package is for this Mac; broad direct distribution still needs stable Developer ID signing and Apple notarization.

The exact optimized source passed **22/22 registered suites and 1,859 checks**. This includes **21 no-network software-update checks**, **10 channel-boundary checks**, **25 privacy checks**, menu/composition ownership, checksum rejection, fixed-origin rejection, no automatic network request, and the complete existing storage/input/window suite. The run found and fixed a two-display edge case: releasing the board below a non-main display could select the other display as a fallback. The final window resize run keeps the board on its active display and clamps the whole panel on screen.

Separate synthetic PDF, RTF and H.264 processing passed **39/39** checks. **28 production-view release renders** passed in light and dark, including the Software updates section, grouped imports, compact empty view, Daily, Week, Search, Detail, tasks, Settings and native 2× samples. The refreshed one-page PDF passed extraction, one-page A4 geometry, boundary checks and visual inspection.

The optimized direct build is **0.3.0 (25)** with source fingerprint `2a81ade40c1f47a608216bdc4e29e1a2af4bb552152f9139e7ea94a1ba96ab86` and executable SHA-256 `69ce68583abbe2fa702be6b17e7039d072c90eeb27bb4311da744c46c7eeedc7`. The final update asset is **2,895,714 bytes**, SHA-256 `d85be187dc910be4436f20c349595fd0d0d9d9093d6089d415b9be49753b0cbb`. Packaging exercised the exact helper through fresh install, replacement, backup and downloaded-package modes at isolated destinations.

Static Store packaging passed **20/20** checks. Release preflight now has **two environment/owner blockers**: the Apple Developer Team ID and full Xcode. The configured GitHub privacy/support URLs pass the offline URL gate; Store signing, archive validation, App Store Connect metadata and Apple review remain external.

[Public release verification](../docs/qa/0.3.0/release-publication.json) · [Full optimized run](../docs/qa/0.3.0/full-run/report.json) · [Media integration](../docs/qa/0.3.0/media-integration-v0.3.0.log) · [Release render manifest](../docs/qa/0.3.0/release-ui-renders.json) · [Static Store preflight](../docs/qa/0.3.0/app-store-preflight-static-v0.3.0.log) · [Release preflight](../docs/qa/0.3.0/app-store-preflight-release-v0.3.0.log).

## Appearance controls and grouped imports — 0.2.2 (24)

Settings now has a persistent **Dark mode** switch and a **Transparency** slider from 35% to 100% board opacity, with the existing 75% value as the default. Light and dark mode are explicit app preferences and update the open board immediately. Malformed or non-finite saved appearance values fall back safely without touching capture data.

Files supplied by one explicit paste or drop now appear under one compact caption card in Daily and Week. Every original remains an independent verified archive record and can be opened separately. The shared card exposes one Comment, Reminder, minimize/expand and confirmed batch-removal control. Its boundary is derived from the immutable receipt instant already assigned to the input batch, so grouping survives archive reopen without a metadata migration; unrelated text in the same transfer remains its own card.

The exact Release source passed **20/20 suites and 1,825 checks**, including new preference validation, native Finder batches, promised-file batches and archive-reopen grouping. Local PDF, RTF and H.264 processing passed **39/39**. **28 production-view renders** passed with the production Dark mode preference as the only appearance driver; grouped cards and Settings were inspected in light and dark, including native 2× samples.

The optimized ARM64 build, strict signature, generated Xcode inventory and **18/18 static App Store packaging checks** passed. Version **0.2.2 (24)** is installed and running from `~/Applications/DaBin.app`; the installer left the capture archive untouched and preserved the previous app. The dedicated update ZIP passed isolated fresh-install, replacement, backup, signature, hash and live confirmation-dialog checks. The live rehearsal was cancelled before installation.

[Release evidence](build/qa/release-v0.2.2.json) · [Full optimized run](build/qa/runs/20260923T121820562041Z/report.json) · [Production renders](build/qa/screenshots/release-ui-renders.json) · [Media integration](build/qa/media-integration-v0.2.2.log) · [Static App Store preflight](build/qa/app-store-preflight-static-v0.2.2.log).

## Translucent board and visible capture actions — 0.2.1 (23)

The floating board now draws its base surface at exactly **75% opacity** over the clear native panel. Text, icons, previews and controls remain fully opaque. Every capture card in Daily, Week, Search and Reminders retains a visible minimize/expand button and a separate trash button; both now use larger purple icon surfaces. Delete still requires confirmation and preserves the source file. Minimize remains persistent and keeps the capture searchable, editable and available in Detail.

The complete optimized suite passed **20/20 suites and 1,812 checks**. The additional check locks the board opacity at 0.75. Removal/minimize persistence, rollback, reminder cleanup, 203 two-display window checks, 138 Daily input checks, weekly cards and filter resizing all pass. The separate PDF/RTF/H.264 and optional public-link run passed **41/41**, for **1,853 current automated checks** in total.

**26 production-view renders** passed in light and dark appearances, including four native 2× Retina samples. Direct PNG inspection measured **0.7490 alpha** at unobstructed board-background points in both appearances, the 8-bit representation of 0.75. The new capture controls fit expanded and minimized cards without clipping.

[Full optimized run](build/qa/runs/20260923T100551361291Z/report.json) · [Current renders](build/qa/screenshots/release-ui-renders.json) · [Render log](build/qa/release-ui-v0.2.1.log) · [Media integration](build/qa/media-integration-link-v0.2.1.log) · [Opacity/action evidence](build/qa/translucency-v0.2.1.json) · [Release build](build/qa/build-v0.2.1.log).

A dedicated local update ZIP now contains the verified DaBin app, a native **DaBin Update.app**, the PDF guide, instructions and a hash manifest. The exact updater binary passed an isolated fresh install and a second replacement run. The second run created and verified one previous-app backup; both installed copies matched the Release executable hash and strict signature. Its live confirmation showed the current and update versions and the archive-preservation explanation; Cancel exited without installing. The rehearsal used a temporary destination, did not quit the installed app and did not open the production archive. [Update-package evidence](build/qa/update-package-v0.2.1.json).

## Native standalone refactor — 0.2.0 (22), 23 September 2026

**Installed local Release candidate; all registered local automated suites pass. App Store distribution still needs owner and Apple release inputs.** The optimized ARM64 build passed compilation with warnings treated as errors, strict local signing and verified standalone packaging. After the Mac was unlocked, one clean full run passed **20 of 20 suites**. Input hashes remained stable throughout the run.

### Architecture and reliability changes

- Swift/AppKit/SwiftUI application with its own resources and only Apple system-framework dependencies. No browser runtime, server, helper install or downloaded code is required.
- A composition root owns storage, services, shared preferences, native panels and commands. The small macOS delegate handles launch, reopen and safe quit. Native About, Hide, Show All, app commands and responder-chain editing are explicit.
- The 1,129-line board view is now a 132-line shell with cohesive feature files and shared components. The UI split preserved all 27 existing declaration bodies apart from visibility needed between files.
- Startup/shutdown is explicit and idempotent. Timers, notifications, keyboard monitors, preview work, hosting views and callbacks are released. A regression exposed a retained SwiftUI view at shutdown; detaching hosting views fixes it. Stale corner callbacks cannot reopen a stopped session.
- Preview cancellation now reaches native QuickLook/video requests promptly. Concurrent preview-cache directory creation tolerates a verified directory created by another worker while rejecting symlinks or files.
- One source inventory drives local build, Xcode and tests. Release compilation uses ARM64, optimization, whole-module compilation and warnings as errors. Symbols are outside the app. Build/test/package receipts preserve hashes and failures.

[Architecture](ARCHITECTURE.md) · [Release build log](build/qa/build-v0.2.0.log) · [Build receipt](build/build-receipt.json).

### Full optimized QA results

| Suite | Passed checks / outcome |
| --- | ---: |
| Theme settings and contrast | 153 |
| Privacy information | 24 |
| Domain/persistence/search | 185 |
| Archive layout and path safety | 50 |
| Archive store and recovery | 81 |
| Removal/minimize/source preservation | 76 |
| Preview/reminder services | 61 |
| Scoped storage and 1,000-record fixture | 22 |
| Lifecycle/cache recovery | 22 |
| Application ownership/menu/shutdown | 29 |
| Native preview cancellation/shutdown/concurrent cache | 130 |
| Tasks and carryover | 109 |
| Capture actions and deletion races | 30 |
| Weekly state | 99 |
| Paste/drop representations and promised-file intake | 103 |
| **15 non-focus suites subtotal** | **1,174** |
| Weekly native windows | 76 |
| Filter/minimize/expand panel transitions | 110 |
| Native robot drag destination callbacks | 110 |
| General native windows across two displays | 203 |
| Daily paste/drop, shortcuts and controller integration | 138 |
| **20-suite optimized total** | **1,811** |
| Separate real-media/public-link integration | 41 |
| **Complete automated total including media** | **1,852** |

The first run while macOS was locked retained two general-window keyboard-focus failures and one Daily key-window failure. After unlocking, the complete suite was rerun from the start without weakening or excluding those assertions: all **203/203** general-window checks and all **138/138** Daily checks passed. The final report below is the unlocked run.

The runner used Swift 6.3.2, SDK 26.5, macOS 26.6.2, ARM64, `-O` and whole-module optimization. Input hashes did not change during the run. Final production source/resource hashes were compared with the built application receipt and match. Temporary archives, private pasteboards and fake notifications protected real captures. Expected corrupt-store diagnostics belong to an intentionally invalid fixture.

[Full run and every per-suite log](build/qa/runs/20260923T094648766418Z/report.json) · [Media integration](build/qa/media-integration-link-v0.2.0.log) · [Live release verification](build/qa/live-release-v0.2.0.json) · [Final source/build/package evidence](build/qa/final-source-v0.2.0.json).

### Visual and media QA

**26 production-view layouts were individually reviewed:** 22 at 1× and 4 rendered directly at 2× on an actual Retina backing surface. Coverage includes light/dark compact Daily, empty Daily, minimized task, full/narrow Week, contextual Search, fitted Detail preview, scrolled Detail editor, Settings top/bottom and New Task. Header geometry, action controls, fitted previews, scroll areas, typography and icon rendering passed the reviewed fixtures. Retina samples were inspected at original resolution. No screenshot was enlarged to simulate Retina.

[Render manifest and review limits](build/qa/screenshots/release-ui-renders.json) · [Render execution log](build/qa/refactor-release-ui.log).

The separate optimized media run passed all 41 checks: synthetic PDF/RTF/H.264 MOV previews, original-byte preservation, nonblank fitted thumbnails, distinct decoded video frames, reopened metadata and portrait/landscape PDF pages fitting ordinary/narrow viewports. Two checks exercised Apple's public homepage with isolated opt-in preferences. No personal file, URL or capture was sent. This sample coverage does not certify every third-party format or codec.

Live verification of the installed app passed weekly navigation, empty-day/task filtering, contextual search, settings, the complete in-app privacy explanation, hide/keyboard reopen and a fitted document preview with its source location. No production capture was changed. A separately signed 0.2.0 QA app with an isolated sandbox passed direct Daily paste, newest-first ordering, minimize/expand, task creation, Task → Completed → Task, comment save and search-by-comment with neighboring context. Its two fictional records and sandbox were removed after verification.

CUA's synthetic drag still ends its native dragging session before AppKit reports a destination callback; the isolated diagnostic records that limitation. Production native destination callbacks, copy-only transfer rules, file/text representations, exact source bytes and controller integration pass the automated suites. A physical Finder/browser drag remains a manual acceptance check. Real notification permission/delivery/reopen was not changed because enabling notifications is a user-controlled system permission; VoiceOver interaction, Spaces/Hot Corners behavior and macOS 14/15 runtime acceptance also remain external coverage. “Pixel perfect” across every display, accessibility setting and supported OS cannot be established from one machine.

### Installed application and standalone ZIP

DaBin **0.2.0 (22)** was installed at `~/Applications/DaBin.app` after the previous app quit normally. Its prior version is preserved at `~/Applications/.DaBinBackups/20260923-102137-96f927b9.app`. Strict signature and executable-hash verification passed. The installed app was exercised live in the unlocked session and left on today's Daily view with All selected. The Desktop shortcut still points to this installation. No personal capture was added, edited, minimized or removed by QA.

[Installed verification](build/qa/installed-app-v0.2.0.json).

`../output/downloads/DaBin-0.2.0-AppleSilicon.zip` contains the standalone application, friendly launch instructions, the existing one-page PDF guide and a file manifest. Packaging verified Release/ARM64/system-library dependencies, every ZIP hash, extracted executable permissions and strict extracted-app signing. It excludes developer caches and personal captures. The package remains locally ad-hoc signed and has not been notarized or approved by the Mac App Store.

### Store gate

**18 static source checks pass; four release inputs remain blocked:** full Xcode, Apple Developer Team ID, real privacy-policy URL and real support URL. Publisher identity, Bundle ID ownership, distribution signing/validation, App Store Connect metadata and Apple review are also necessary. No account, certificate or public submission was changed. See [App Store readiness](APP_STORE_READINESS.md).

## Previous 0.1.20 cycle (historical evidence)

## Historical update: 0.1.20 (21)

**Installed. Local automated QA passed in the areas listed below; live focus/notification acceptance and Mac App Store submission remain incomplete.** This is not an unconditional release sign-off.

### Changes delivered

- Every capture has a small **minimize/expand chevron** and **trash icon** in Daily, Week, contextual Search and Reminders. Minimized state persists, keeps title/time/type or task toggle and Comment/Reminder controls, and does not remove content from search or full Detail.
- Removal requires one confirmation, deletes only that capture's DaBin-owned records/copies, clears its reminder, and preserves source files and other captures. Durable removal intent retries interrupted cleanup before import recovery; stale service writes cannot restore a deleted record. Background preview work is drained first. Quitting is blocked while removal and reminder cleanup are still in progress.
- Daily's bottom edge animates during minimize/expand with its header fixed. Height accounts for long titles, comments and task creation labels so controls remain in the initial viewport where screen space permits. Taller collections remain scrollable.
- Detail now explains failed previews and expired reminders. Expired reminders guide users to choose a future time. Lost link thumbnails can rebuild only when website previews are enabled; metadata-only cards do not refetch unnecessarily.
- Settings includes an offline privacy policy and clearer optional website-preview disclosure. Both builds bundle the policy and privacy manifest; release metadata includes the Productivity category. Release signing configuration, a preflight and archive helper are supplied.

### Automated checks on this update

| Suite | Passed checks |
| --- | ---: |
| Theme persistence and contrast | 153 |
| Privacy information and manifest | 24 |
| Domain, persistence, classification and search | 185 |
| Dated archive layout/path safety | 50 |
| Archive integration and recovery | 81 |
| Removal, minimize, interruption and source preservation | 76 |
| Preview/reminder services and deletion races | 61 |
| Scoped storage and 1,000-record benchmark | 22 |
| Lifecycle/cache recovery | 22 |
| Task workflow and carryover | 109 |
| Capture actions, confirmation state, drafts and reminder deletion races | 30 |
| Weekly state | 99 |
| Input representations/promises/partial failures | 103 |
| **Storage/service/state subtotal** | **1,015** |
| Weekly native window states | 76 |
| Native filter/minimize/expand panel transitions | 110 |
| Native robot drag destination callbacks | 110 |
| Real PDF/QuickLook/video integration and optional public-link smoke | 41 |
| **Complete passing suites total** | **1,352** |

The main storage log contains the first 67-check removal suite and 28-check action suite. The final targeted reruns extend those to 76 and 30, respectively; the totals above use the final count once per suite. The other final-source suites retained their passing results. The media network run includes the same 39 local checks plus 2 website checks; these are counted once. Fixtures used temporary archives, private pasteboards and fake notifications. No real capture was removed or minimized by QA. The expected corrupt-database messages verify preservation of a deliberately invalid test store.

Evidence: [storage regression](build/qa/full-qa-storage-v0.1.20-final.log), [final removal](build/qa/capture-removal-v0.1.20.log), [final capture actions](build/qa/capture-actions-v0.1.20.log), [final resize](build/qa/FilterResizeTests-v0.1.20-final.log), [weekly](build/qa/WeeklyWindowTests-v0.1.20-final.log), [robot](build/qa/RobotDropTests-v0.1.20-final.log), [media and public link](build/qa/media-integration-link-v0.1.20.log).

A 1,000-record fixture saved one scoped state update in about 0.0030 seconds and one text preview update in about 0.0025 seconds. Performance values are local measurements, not a cross-device guarantee.

### Visual and real-media verification

**22 native capture-action layouts** and **6 recovery-guidance layouts** were visually inspected in light/dark appearances. The action set uses production Daily sizing and includes expanded/minimized long notes, images, open/completed tasks, full Week and narrow Week. Comment, Reminder, minimize and remove controls fit; title/time/task status remain readable. Initial clipping candidates are clearly retained under `build/qa/diagnostics/`, outside the approved render manifests. These are production-view renders, not live pointer interaction.

[Capture-action render manifest](build/qa/screenshots/capture-actions-renders.json) · [Recovery-guidance manifest](build/qa/recovery-guidance/recovery-guidance-renders.json).

A separate privacy-sheet probe passed **11 checks**, with **four light/dark top/bottom renders** of the full bundled policy. All six sections, Done, and the data-folder control are readable and reachable; missing public URLs do not create invented links. No foreground application change occurred. [Privacy render manifest](build/qa/privacy/privacy-renders.json) · [Privacy probe log](build/qa/privacy/privacy-render.log).

Real media integration generated synthetic PDF, RTF and H.264 MOV files and exercised the production preview service: nonblank thumbnails, unchanged original hashes, distinct decoded video frames, persisted state, and native fitted-PDF geometry for both pages at two viewport sizes passed. A separate opt-in test fetched Apple's public homepage using isolated preferences; no personal content or saved URL was sent. Unsupported or malformed formats are retained with an original-file fallback; testing these sample formats is not a claim that every third-party format/codec renders.

The implemented categorization is by content type. Automatic AI project assignment from the original concept is not implemented. Folder and symbolic-link imports are rejected with feedback; this build accepts individual supported transfer representations, not every possible draggable object.

### Locked-session limits and outstanding acceptance

macOS was confirmed locked. The general window suite attempted all 203 assertions: 201 passed and **2 keyboard-focus assertions failed**. The Daily suite stopped at its native Edit-routing focus check. These failures are retained in the report and were not disabled or counted in the complete passing-suite total. The locked session prevents a final determination of those focus behaviors on this build; the earlier unlocked 0.1.18 run passed, but that is historical evidence only.

[Window attempt](build/qa/WindowTests-v0.1.20.log) · [Daily focus attempt](build/qa/DailyCaptureTests-v0.1.20.log).

Still needed: unlock and rerun those two suites; live collapse/expand and Remove/Cancel interaction on fictional captures; physical Finder/browser drag-and-drop and hover Control-V; notification permission, actual timed delivery while running/quit and notification-click reopening; VoiceOver/system accessibility interaction; oldest-supported macOS and hardware/Spaces/Hot Corners coverage. Unit scheduling and native drag callbacks do not replace those checks.

### Build, installation and App Store result

The final native ARM64 build and strict installed-app signature passed. DaBin quit normally through its own application handler before replacement; no process was forcibly terminated. Version **0.1.20 (21)** was installed at `~/Applications/DaBin.app`, with the previous app saved at `~/Applications/.DaBinBackups/20260923-095330-1ff6d689.app`. The app was launched and its running process observed. The installed executable and bundled privacy resources match the final build. Live visual launch verification remains blocked by the locked session. The existing Desktop link continues pointing to this installation.

[Build log](build/qa/build-v0.1.20.log) · [Installed verification](build/qa/installed-app-v0.1.20.json) · [Final source/resource hashes](build/qa/final-source-v0.1.20.json).

**App Store submission is blocked.** Thirteen source packaging checks pass; the release gate identifies four missing inputs: full Xcode, the Apple Developer team, published privacy-policy URL and real support URL. App Store signing, Bundle ID ownership, distribution validation, listing metadata/contacts and Apple review remain necessary. The current app is an ad-hoc local development build. No credentials were accessed and no app/policy was published or submitted. [Apple requirements audit and release workflow](APP_STORE_READINESS.md).

## Earlier recorded QA cycles

Previously installed version: **0.1.19 (20)** repairs the weekly entry control: **Today opens This Week**, with today and the preceding six dates. The weekly control reads **This Week** and all seven columns remain visible with no captures or tasks. The directional slide remains; columns no longer depend on an opacity animation to become visible. **175 targeted checks passed:** 99 weekly state checks and 76 native weekly window checks. **8 native renders** cover empty Daily/Week, empty Tasks and a narrow weekly viewport in both appearances. Native build, strict installed-app signing and plist/project validation passed. [State checks](build/qa/weekly-state-tests-v0.1.19.log) · [Window checks](build/qa/weekly-window-tests-v0.1.19.log) · [Renders](build/qa/weekly-entry-renders-v0.1.19.log) · [Render manifest](build/qa/screenshots/weekly-entry-renders.json) · [Build](build/qa/build-v0.1.19.log).

**Live navigation passed in the installed app:** select an empty Links filter in Daily → click Today → the window changes to Week, the control reads This Week, and all seven date headings show zero captures with seven No links messages. Clicking an empty day opens that date in Daily; clicking Today opens the current week again. All was restored and the app was left on This Week, showing the existing archive. No captures, tasks, comments or reminders were added or edited. The previous app is preserved at `~/Applications/.DaBinBackups/20260923-084418-b70795c3.app`. [Live verification](build/qa/live-weekly-entry-v0.1.19.json).

The optional own-process SwiftUI accessibility probe exposed only host nodes; that unsupported test approach is retained as a diagnostic, outside the passing suite. The actual buttons and seven empty headings were verified through CUA in the running installed app instead. Native tests cover empty-store expansion, every empty filter, selecting an empty day, calendar boundaries, drafts retained and unchanged persisted storage.

The preceding **0.1.18 (19)** adds direct paste and drag-and-drop to Daily, using the existing capture/import pipeline. **647 targeted checks passed:** 138 new Daily capture checks, 103 input lifecycle checks, 203 native window checks, 93 filter-resize checks and 110 robot-drop regression checks. Native build, strict installed-app signature and plist/project validation passed. [Daily capture checks](build/qa/daily-capture-v0.1.18.log) · [Input lifecycle](build/qa/InputTests-v0.1.18.log) · [Window regression](build/qa/WindowTests-v0.1.18.log) · [Filter regression](build/qa/FilterResizeTests-v0.1.18.log) · [Robot regression](build/qa/RobotDropTests-v0.1.18.log) · [Build](build/qa/build-v0.1.18.log).

Tests cover text/link/image/file drops, durable local originals, source bytes and timestamps, unsupported/move-only/cancelled drops, normal child hit testing, temporary highlight lifecycle, Control-V/Command-V, Edit → Paste responder-chain resolution, repeat/duplicate protection, normal native text editing, failure handling, and navigation while a capture is saving. They exposed a pre-existing RobotView shortcut bug: reading the mouse-only `NSEvent.eventNumber` on a key event can throw an AppKit exception. Both robot and Daily handlers now deduplicate using key-safe metadata, with a regression test for distinct objects representing the same key event.

**Live paste verification passed** in a separately signed QA app with its own sandbox: pasting a fictional note directly into Daily created one visible capture and displayed saved feedback. An additional document appeared through user interaction during that check; its saved test-app capture was preserved, with transfer preference requested. It was not inspected or included in this delivery. A physical Finder-to-Daily drag was not completed by the automation in this cycle; native destination callbacks and hit routing are tested above. The normal app was quit cleanly, installed, reopened on Daily, and showed the same four existing captures for today. The previous app is preserved at `~/Applications/.DaBinBackups/20260923-083351-7f1b6a77.app`. [Live verification](build/qa/live-daily-capture-v0.1.18.json).

The included **0.1.17 (18)** filter update keeps Daily/Search headers fixed and eases the bottom edge over 0.38 seconds. Growth stops at the display bottom and leaves overflow to existing scroll views. Its original 93 filter/window and 61 weekly checks passed. The former locked-session focus and installation block is now resolved: all 203 general window checks and 93 filter checks passed on the final 0.1.18 source, and the combined update is installed. [Original weekly checks](build/qa/weekly-window-tests-v0.1.17.log).

The preceding **0.1.16 (17)** adds **Settings → Theme color**, with six presets, a native custom color well and Reset. **153 preference/contrast checks** passed for persistence, invalid stored values, color-space conversion and light/dark accents. **19 native renders** passed, covering all presets, custom Settings/Daily/detail, both appearances and narrow Settings. The selected accent reaches filters, dates, actions, the logo and carryover frames; task status colors retain their red/green meanings. [Theme checks](build/qa/theme-settings-v0.1.16.log) · [Theme renders](build/qa/theme-renders-v0.1.16.log) · [Render manifest](build/qa/screenshots/theme-renders.json) · [Build](build/qa/build-v0.1.16.log).

Live verification in the installed app passed: Purple → Teal updated immediately; quit/relaunch retained Teal in both Daily and Settings; Reset restored Purple and the correct selected-state accessibility labels. The native Custom theme color well is present; custom conversion and persistence were exercised by isolated model checks, while separate macOS color-panel editing was not automated. Native build, strict installed-app signature and plist/project validation passed. No captures were added or edited. Previous app preserved at `~/Applications/.DaBinBackups/20260923-073248-6490b52e.app`. [Live theme verification](build/qa/live-theme-v0.1.16.json).

The preceding **0.1.15 (16)** fits previews to their compact viewport while preserving proportions. **16 image/document renders** pass four-corner raster checks across tall/wide images, Daily thumbnails, 260/380-point widths and both themes. **8 additional PDF renders** verify surrounding layout only: macOS view caching omits PDFKit's tiled page drawing. **18 native PDF checks** verify complete-page fit, portrait/landscape pages, narrower bounds, page retention, navigation and URL changes. Native build, clean-copy signing, strict installed-app signature and project/plist validation passed. [Preview render log](build/qa/preview-fit-v0.1.15.log) · [Render manifest](build/qa/screenshots/preview-fit-renders.json) · [PDF checks](build/qa/pdf-fit-probe-v0.1.15.log) · [Build](build/qa/build-v0.1.15.log).

Live CUA verification of the production PDF component in an isolated fixture app passed: the complete portrait page and complete landscape page both display all four coloured corner markers; Next changes 1/2 to 2/2, and Previous returns to 1/2 with the correct disabled end buttons. This resolves the blank cached-PDF snapshot question without substituting generated page pixels for a real native preview. No personal captures were involved. The briefly locked screen was unlocked by the user, and the app was then quit cleanly and updated. Previous build preserved at `~/Applications/.DaBinBackups/20260923-072422-b5fe4d9d.app`. [Live verification record](build/qa/live-preview-fit-v0.1.15.json).

The preceding **0.1.14 (15)** repairs direct file/text drop behavior on the robot, including while Daily or Week is open. **416 targeted checks passed:** 103 input lifecycle checks, 110 robot/drop integration checks and 203 existing native window checks across two displays. Native build, strict installed-app signature and project/plist validation passed. The app was quit cleanly, installed, and reopened on today's Daily view. Previous app preserved at `~/Applications/.DaBinBackups/20260923-065654-989395b5.app`.

New tests cover native multi-file URL representations and transfer metadata, selected plain/RTF/browser text, no payload reads during hover, source bytes and timestamps preserved, copy-only acceptance, rejected/cancelled drops, the robot artwork/badge hit target, all corners while Daily is open, digestion visibility, and retirement. A first-open Daily board keeps its top-left and display after receiving a drop at a different corner and resizing; no unintended placement preference is saved. Tests use temporary archives and private named pasteboards. [Input log](build/qa/input-drag-v0.1.14.log) · [Robot/drop log](build/qa/robot-drop-v0.1.14.log) · [Window log](build/qa/window-tests-v0.1.14.log) · [Build](build/qa/build-v0.1.14.log).

**Live drag limitation:** the isolated native fixture launched, but CUA's drag gesture delivered mouse events without AppKit destination callbacks, so no fixture transfer completed. This is not a live Finder/browser-to-sandbox pass. The production callback/import path is covered by the tests above; a physical cross-application drag remains a manual check. The diagnostic is retained in [native drag attempt](build/qa/native-drag-attempt-v0.1.14.json). `scripts/build_drop_qa.sh` builds a fixture-only app for repeating native drag checks; its archive is separate from normal DaBin. No personal capture content was added or edited by this update. Broad storage tests and board renders were not repeated for this input change.

The preceding **0.1.13 (14)** adds the seven-day weekly board opened from Daily's date. **447 targeted checks passed:** 109 existing task checks, 74 weekly state checks, 61 weekly window checks and all 203 existing window checks across two displays. **60 native view renders** passed, including populated/empty/task-filter weeks, both themes and an 800-point narrow layout. Native build, clean-copy signing and project/plist validation passed. [Task regression](build/qa/task-regression-v0.1.13.log) · [Weekly state](build/qa/weekly-state-v0.1.13.log) · [Weekly windows](build/qa/weekly-window-tests-v0.1.13-unlocked.log) · [Existing windows](build/qa/window-tests-v0.1.13-unlocked.log) · [Build](build/qa/build-v0.1.13.log) · [Renders](build/qa/render-v0.1.13.log).

Native window tests verify both unfolding directions, actual intermediate resize frames, screen clamping, rapid reversal, compact-position restoration, detail return, weekly dragging and the Reduce Motion policy. Calendar tests include year/leap-month/DST boundaries, midnight/wake, filters and unchanged archive bytes. The initial locked-screen run failed two keyboard-focus assertions; both passed after unlocking without weakening the assertions. The last accessibility-only refinement was then confirmed in the installed app: unselected Tasks no longer announces Selected, and decorative checkmarks are hidden from the accessibility tree.

Live CUA verification passed: date → seven side-by-side days; Tasks filter → one existing task; day heading → compact Daily on that day; Today → current day; weekly capture → detail → original week. The app was quit cleanly, updated, reopened, and left on the current week with All selected. The same three existing captures remain; no live records were added or edited. All accumulated updates since 0.1.8 are installed. The original 0.1.8 app is backed up at `~/Applications/.DaBinBackups/20260922-232649-e38ec038.app`; the final installation also retained its preceding candidate. [Live verification record](build/qa/live-weekly-v0.1.13.json).

The included **0.1.12 (13)** change moves capture types below the time, puts the task status toggle there without a duplicate label, increases row titles exactly 15%, and adds the purple checkmark Tasks filter. **185 domain assertions + 109 task workflow checks (294 total)** and **52 native view renders** passed, together with native build/signing and project/plist validation. Tasks includes open/completed tasks while respecting creation, carryover and reminder dates; Search restricts hits to tasks while preserving neighbor context. Native renders cover the new task/file filters, task search, notes, media and scheduled-task frames in both themes. The status toggle is a sibling of the open-capture button. [Domain tests](build/qa/domain-v0.1.12.log) · [Task tests](build/qa/task-filter-v0.1.12.log) · [Build log](build/qa/build-v0.1.12.log) · [Render log](build/qa/render-v0.1.12.log).

The included **0.1.11 (12)** change shows unfinished tasks with reminders at the top only on their reminder date; tasks without reminders retain daily carryover. Same-day reminders receive the same purple frame, once. Original-day records are preserved. **100 task workflow checks** (38 new reminder-day checks), **46 native view renders**, native build/signing and project/plist validation passed. Tests cover before/on/after dates, midnight transitions, completion/reopening, edits/removal, filtering, current-local reminder dates, no duplicates and unchanged original archive locations. Before/day/after layouts were inspected in light/dark mode. [Task tests](build/qa/task-reminder-day-tests-v0.1.11.log) · [Build log](build/qa/build-v0.1.11.log) · [Render log](build/qa/render-v0.1.11.log).

The included **0.1.10 (11)** change replaces the Daily heading with a custom native DaBin wordmark and metallic purple robot-bin emblem. The existing 30-point header and drag overlay are retained. Native build/signing, project/plist validation and **40 native view renders** passed. The light/dark logo, carried-task rows, toolbar spacing and compact empty layout were visually checked. No behavior or storage logic changed in this logo update. [Build log](build/qa/build-v0.1.10.log) · [Render log](build/qa/render-v0.1.10.log).

The included **0.1.9 (10)** change adds unfinished-task carryover at the top of Daily, original creation dates and thin purple frames. **62 task workflow checks** (32 new carryover checks) and **40 native view renders** passed. Coverage includes skipped days, year/month boundaries, filters, completion/reopening, unchanged original archive locations, no duplicate records, time-zone receipt dates, midnight refresh and the actual calendar-day notification. Light/dark carryover renders were inspected. Native build/signing and plist/project validation passed. [Task tests](build/qa/task-carryover-tests-v0.1.9.log) · [Build log](build/qa/build-v0.1.9.log) · [Render log](build/qa/render-v0.1.9.log).

The earlier 0.1.9–0.1.12 installations were held while the screen was locked; that installation block is now resolved by 0.1.13 above. The full storage/service suite was not rerun for these scoped interface updates; the affected task, weekly and window suites were exercised.

The **0.1.8 (9)** release made the title/blank header move the board, with a locally remembered position across route changes, hiding and relaunch. Native build/signing, **203 window checks across two displays**, and **38 view renders** passed. New checks dispatch mouse events directly to the actual native header, verify no snap-back while dragging or resizing, restore saved placement, and recover from invalid/disconnected-display coordinates. A live CUA drag on the installed app successfully saved a new window position. [Window log](build/qa/window-tests-v0.1.8.log) · [Build log](build/qa/build-v0.1.8.log) · [Render log](build/qa/render-v0.1.8.log) · [Live movement evidence](build/qa/movable-daily-v0.1.8.json).

The preceding **0.1.7 (8)** update enlarged capture-row timestamps by 15% (11 → 12.65 pt), verified by native builds and renders. The full QA cycle below covers **0.1.6 (7)**; the storage/service logic was not changed or broadly retested for these UI follow-ups.

**657 automated checks passed. 38 native view renders passed. Live native capture, search, comment, task and relaunch workflows passed.** Notification delivery and some cross-application input checks remain open; this is not an unconditional release sign-off.

## Fixes made during this cycle

| Finding | Repair and verification |
| --- | --- |
| One preview/reminder update rewrote the whole archive and blocked the UI | Services save only changed records. In a synthetic 1,000-record archive, one state update improved from approximately 2.14 seconds to **0.0027 seconds** in the final run. Scoped-save tests verify unrelated metadata and sidecars remain untouched. |
| Failed notification-state writes could suppress later retries | Restore the previous in-memory state after persistence failure; a later reconciliation is proven to save it successfully. |
| Notification permission changes required manual retry/relaunch | Reconcile on activation and wake, without requesting permission. Event bursts coalesce; tests cover permission changes and concurrent events. |
| Deleted thumbnail caches were not rebuilt at launch | Pass all captures to the preview service; missing local thumbnails regenerate and intact thumbnails are skipped. |
| Capture failures displayed a success icon | Explicit success/warning/error message types and matching icons; partial batches have warning feedback. |
| New task reminder failures were hidden after returning to Daily | Scheduling/permission failures are visible on the board; retries update the message. |
| Partial capture failures sounded successful to assistive technology | The robot announcement now identifies both saved and failed items. |
| Reminder failures remained after clearing/completing the task | Feedback belongs to its capture and current reminder revision; clearing removes the matching notice without erasing unrelated errors or restoring stale async messages. |

## Automated results

| Suite | Passed checks |
| --- | ---: |
| Domain, persistence, classification and contextual search | 171 |
| Dated archive layout and path safety | 50 |
| Archive integration, migration and interruption recovery | 81 |
| Preview/reminder services | 36 |
| Scoped persistence, failures and 1,000-record archive | 22 |
| App lifecycle and missing-cache recovery | 22 |
| Task workflow and feedback races | 30 |
| Pasteboard and promised-file lifecycle | 57 |
| Native window states across two attached displays | 188 |
| **Total** | **657** |

[Final full-suite log](build/qa/full-qa-tests-v0.1.6-final.log).
All suites ran against the final source. Fixtures use temporary stores, private named pasteboards and fake notification clients. The automated suite never reads the general clipboard or personal captures. Expected Core Data diagnostics come from an intentionally corrupt fixture; the fixture verifies preservation of its bytes.

The first window attempt failed while macOS was locked. After unlocking, the full window suite passed twice. Assertions were not disabled: the runner now reports every independent failure and still exits unsuccessfully if any fail. It checks actual NSPanel/NSHostingView instances, internally supplied pointer positions, all four corners, retreat, focus acquisition/release, drag exclusion, keyboard routing and two-screen geometry. It does not synthesize a physical cross-app drag.

## Native rendering and live interaction

**38 production-view renders** cover light/dark Daily, compact empty board, media, contextual search, source paths, comments/reminders, active/completed tasks, task forms, Settings, capture errors and notification warnings. Inspected layouts show no clipping of essential controls. The robot changed **15,499 raster bytes** between active frames and **0 bytes** while inactive.

[Render log](build/qa/full-qa-render-v0.1.6-final.log) · [Render manifest](build/qa/screenshots/native-view-renders.json).
These are native view snapshots, not desktop screenshots. Live desktop screenshots and accessibility trees were inspected separately through the native UI tool.

Live testing used the isolated bundle `com.dabin.mac.qa.cycle58ff3dc821`, with four fictional captures in its own sandbox:

- Text and URL pasted directly to the robot, then visible in Daily newest first.
- Search for the fictional URL returned its date, the matching link and the immediate note before and after. Selecting Links retained the neighboring text context.
- A comment saved in Detail appeared on Daily and survived quit/relaunch.
- The plus button created a task at the top of Daily. Task → Completed → Task worked and the reopened task survived relaunch.
- Ordinary copied text honestly showed unavailable source metadata. The link showed its exact URL.
- Show saved folder opened the matching year/month/day/capture folder in Finder, with readable generated records.
- Saving a reminder retained its desired date when native authorization failed and displayed a clear error. Clearing the reminder was exercised; the stale-error finding was then repaired and covered by final regression tests.

The live run used the 0.1.6 QA candidate. The final feedback-cleanup adjustment was subsequently covered by the full suite, new renders and the rebuilt installed application. QA data was retained separately; it was not seeded into normal DaBin storage.

## Notification integration: permission response still needed

The temporary QA application under `/private/tmp` was rejected by macOS notification client validation. An identical signed copy under `~/Applications` passed validation and macOS presented its permission alert. The desired reminder remained pending while authorization awaited a response. At the end of testing, the synthetic task was marked Completed (the board showed Paused) and the QA app was quit, so it will not produce a later test alert. This controlled comparison resolved the temporary-location rejection without changing signing or entitlements.

Permission approval was requested from the user. **Real notification delivery, delivery while quit and notification-click reopening are not marked passed.** See [scoped diagnosis and Apple API references](build/qa/notification-validation-v0.1.6.md). Fake-client scheduling tests do not substitute for this OS integration check.

## Build, installation and delivery

- Native ARM64 build and strict signature verification passed. Installed app reports **0.1.6 (7)**. [Final build log](build/qa/full-qa-build-v0.1.6-final.log).
- The previous installed app was preserved at `~/Applications/.DaBinBackups/20260922-222611-7c6a798e.app`. The normal app was quit cleanly before replacement. The final installed build was launched through macOS and showed the same three existing captures; no QA fixtures appeared in that archive.
- Xcode project, Info.plist and entitlements passed `plutil -lint`. The new lifecycle source is included in the generated Xcode project.
- The robot SVG remains byte-identical to the supplied handoff.
- The earlier delivered ZIP passed CRC, all 209 manifest hashes, executable permissions and strict signature verification after clean extraction. The final updated delivery is validated again by the guarded packaging script.
- Synced Desktop/Documents app folders can receive FinderInfo attributes from the provider. Clean signed contents and the installed Applications copy are verified; use the installed app.

## Remaining acceptance checks

- Physical-pointer hover with real Control-V from another app, Finder/browser drag-and-drop, live external file promises, and active-drag corner reveal. Finder file-copy/paste automation in this cycle was inconclusive and is not counted as passing.
- Notification permission response, actual timed delivery, delivery while quit, Focus behavior and notification-click reopening.
- Separate Spaces/fullscreen apps, configured macOS Hot Corners, physical display removal and pointer traversal between displays.
- Live website preview fetching, redirects and offline behavior; network previews remained off during this cycle.
- VoiceOver navigation and system Increase Contrast/Reduce Motion. Labels, partial-success announcements and the static Reduce Motion branch were reviewed, but full assistive-technology interaction was not run.
- Intel and macOS 14–25 runtime coverage; Developer ID signing/notarization for distribution; full Xcode build/XCTest execution.

## Environment

Apple Silicon; macOS **26.6.2 (25G83)**; Apple Swift **6.3.2**; Command Line Tools macOS SDK **26.5**; Swift 5 language mode; macOS 14 minimum target. Full Xcode is not installed. Data and QA artifacts stayed local; only synthetic DaBin fixtures were used.

## 6 October 2026 — paused companion / internal TestFlight update0.4.43(98)

Auto Capture Pause now hides the corner/island robot, project sign, save reactions, timer robot and expanded-board decoration. Workspace content remains usable. An emitted Pause value is routed to CornerController before synchronous presenter visibility callbacks, preventing a Published will-set race. Timer receipts and escalation are retained until Resume; saved data is untouched.

Final source fingerprint: `10398967c8129c9a3eceee7d660db94300dd44c589c8738989b91b51ec915304`. All11 selected Store Release suites passed against frozen inputs: ApplicationLifecycle, AutoCaptureService, AutoCaptureRobotPresenter, RobotLifecycle, RobotAppFrame, RobotProjectSignRender, AutoCaptureSignPresenter, RobotWindowTransition, RobotVisualConsistency, TaskTimerRobot and ProjectRecordingRobot. This is affected-scope QA, not a full registered-suite rerun. Initial invalidated/native compile attempts remain recorded.

Exact uploaded build86 production core wrote a fictional schema10 archive. Final build98 read and saved all four records into schema11 and reopened twice, retaining old fields, UUIDs, projects, task planning/comments, drafts and original-file SHA256. Network was denied; explicit temporary roots were used and HOME/CODEX_HOME were preserved. Two harness path-alias failures are retained separately; corrected final run passed. Downgrade to build86 after newer saves is unsupported. No real tester archive or physical TestFlight replacement was tested.

Evidence: `../docs/qa/testflight-upgrade-0.4.43-98-2026-10-06/validation-summary.json`, native run `build/qa/runs/20261006T050402238325Z-app-store/report.json`, upgrade run `/private/tmp/DaBin-Upgrade-98-d_zj3i5k/report.json`. Signed archive/upload/Apple processing/internal assignment are tracked separately in campaign status; public App Store submission is not authorized.
