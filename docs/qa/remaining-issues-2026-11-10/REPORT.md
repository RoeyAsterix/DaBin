# DaBin — fixes and validation, 10 November 2026

**Candidate 0.4.105 (161) is not release accepted.** Current production fingerprint: `3852e5cacfcbb1591ba607f77d99452470887a1ca76607d1e7c0301deb4c90d5`. Native Header, Search, playback and recorder-visibility checks now pass in their recorded scopes. The workspace zoom budget still fails; the canonical VoiceUI hover assertion remains failed. Actual task-drop and hover acceptance was not completed. This QA run left installed build **0.4.104 (160)** unchanged. A subsequent [local update installed and reopened 0.4.105 (161)](../local-audio-option-20261110T193500Z/REPORT.md) to expose voice recording; its separate direct-build and installation evidence does not close these release gates. No new Apple upload or App Review submission has occurred.

**Archive04 was built successfully from this source:** 57 unsigned packaging checks passed, app/dSYM UUIDs match, and all 241 bound inputs stayed unchanged. It remains unsigned and is not an uploadable distribution package. [Artifact and checks](distribution/README.md). Archive03 and the earlier 96-suite / 185-tooling results belong to source `1b6ff94a…`, before the latest UI fixes. [Current status](unlocked-followup-status.json) · [Current evidence index](current-validation.json) · [Final integration integrity](final-integration-integrity.json).

## What changed

- **Bounded voice quit.** Stop/save/transcription shutdown has a 60-second monotonic deadline. Timeout cancels quitting and preserves the ongoing producer and recoverable audio; retries join it, and late completion cannot quit automatically. Save completion uses published state instead of polling. This addresses a source-backed indefinite wait; a physical audio-driver hang was not reproduced, and the deadline cannot force a synchronously blocked main actor/OS call. [Evidence](bounded-quit-design.md).
- **Consistent project filtering.** Filter, checked selection and anchor publish as one snapshot; unchanged writes are skipped. List identity, focus, scroll position and virtualization are retained. Native table warnings remain. [Change receipt](table-warning-probe/atomic-presentation-update.json).
- **Bounded receipt-label reuse.** Immutable formatted dates/clocks reuse a thread-safe 128-entry / 32 KiB string-payload cache. Saved offsets and formatter behavior remain intact; locale/calendar/timezone changes invalidate it, and generation checks reject stale overlapping misses. [Integration](receipt-label-cache/integration.json).
- **Reachable menu and voice-detail accessibility controls.** Explicit SwiftUI child containment preserves separate Plus-menu and voice-playback control identifiers/actions. Current native Header and saved voice-detail checks reach these controls; real pointer-hover acceptance remains open.
- **Hidden recorder animation cleanup.** The recorder observes its attached window's visibility, with weak ownership and generation/identity checks across reparenting. Ordering the window out stops reel animation promptly. The 38-check regression covers visibility, pause, Reduce Motion, reparenting and cleanup.

Test-fixture corrections are recorded separately from product fixes: exact rotor names exclude decorative rims; bounded own-process accessibility initialization exposes lazy SwiftUI nodes; Today native menus temporarily use a visible/key host while other layout checks remain offscreen; Header menu tests asynchronously await the real deferred action. The robot weak-lifetime check uses a weak box to avoid an optimizer warning. No production action is invoked directly to bypass these interactions, and failed receipts remain intact.

## Current-source evidence

The seven-suite current-source run completed **4 passed / 3 failed**, with unchanged inputs. A separate corrected robot fixture then passed. This is selected coverage, not a full current-source suite pass. The production fingerprint above and each runner's selected-input fingerprint are different inventories and must not be substituted for each other.

| Evidence | Outcome |
| --- | --- |
| [Current Store Release production module and seven-suite run](unlocked-voice-fixes-04.json) | Module compiles; Header **5,168**, SearchWindow **202**, SearchInput **1,585** and Playback **28** checks pass. |
| [Current Python/tooling and generated project](offline-unlocked-final/report.json) | **185/185 tests pass:** 112 native Python + 71 scripts + 2 helper; generated-project consistency passes, production inputs unchanged. |
| [Current unsigned archive04](distribution/unsigned-archive-evidence-04/archive-receipt.json) | **57 packaging checks pass**, matching app/dSYM UUIDs, unchanged inputs; not signed, installed or uploaded. |
| [Recorder fixture correction and rerun](voice-robot-fixed-05.json) | **38 checks pass**, inputs unchanged. Earlier compile failure is retained. |
| VoiceUI in the seven-suite run | First **29 checks complete**, including actual Plus choices and saved voice transcript/playback detail. Check30 fails at synthetic hover; the canonical test remains failed, and physical hover remains unverified. |
| [Latest canonical workspace zoom](unlocked-zoom-03/performance.json) | **FAILED:** steady runloop p95 **33.258 ms > 33 ms**; input-to-layout p95 **33.299 ms < 50 ms**. |
| [Short live diagnostic](live-task-attachments/short-live-001/result.json), [monitor](live-task-attachments/short-live-001/monitor.json) | Fictional native workspace advances **37 MainActor heartbeats**, exits normally after **76.67s**, has no unfinished import/voice session, and its owned root is removed after exit. This is health/cleanup evidence, **not successful drag or hover acceptance**. |

Earlier Search activation failures and the 350 ms playback-progress failure were not reproduced in these passes. The observer previously recorded Codex becoming foreground during a Search failure; it does not establish who requested activation. No cause-fixed claim follows from a successful rerun. [Search classification](activation-observer/search-current-canonical-classification.json) · [Playback diagnostic](playback-diagnostic/probe-001/FINDINGS.md).

The live CUA attempts took approximately 760 s and 3,091 s despite requested tool timeouts. They did not provide accepted task-drop/hover observations. The short independent heartbeat/owned-process sample distinguishes a responsive fixture from the unavailable UI inspection; it does not prove every earlier app state was healthy. No live microphone/system-audio session was started. [Live diagnostic findings and retained attempts](live-task-attachments/RUN_NOTES.md).

## Historical cohorts retained

These results remain useful evidence with their own exact inputs; they must not be summed into an all-flows current result.

| Source/scope | Recorded result |
| --- | --- |
| `1b6ff94a…` [desktop-independent Store cohort](store-nonfocus-final-03.json) | **96/96 suites passed**, unchanged inputs. |
| Same source [tooling](offline-final/report.json) | **185 tests:** 112 native Python + 71 scripts + 2 helper; generated-project consistency passed. |
| Same source [window compile-only](offline-final/window-compile-03/report.json) | **64/64 compiled**; no runtime executions by this invocation. |
| Same source [61 unlocked window suites](unlocked-windows-02.json) | **54 passed / 7 failed**. Cross-display fixture: 9,767 checks and 24 native drags on actual 1×/2× displays. |
| Intermediate `1c13770c…` [ten-suite rerun](unlocked-fixes-03.json) | **6 passed / 4 failed**: Daily 351, Workspace 971, Playback 28, SearchWindow 202, SearchInput 1,585 and Today 1,198 passed. Header, hidden-robot animation, VoiceUI detail and zoom failed; later evidence above owns their present status. |
| `1b6ff94a…` [unsigned archive03](distribution/unsigned-archive-evidence-03/archive-receipt.json) | **57 unsigned packaging checks**, matching app/dSYM UUIDs, unchanged inputs. It predates the current UI fixes and is not the current candidate artifact. |

The registry has 96 desktop-independent and 64 window suites. Repeated checks in selected reruns do not add distinct suite coverage. Older final-validation.json and final-build-inputs.json retain the 1b evidence; current-validation.json identifies this later candidate.

## Open performance and warning gates

The latest canonical 30-second zoom workload retains all 160 inputs, 114 durable arrivals and five reading-anchor checks. Steady p95 is 0.258 ms over its unchanged 33 ms limit. The whole run includes a 193.654 ms interval and five intervals over 100 ms. This native/offscreen metric is not physical input-to-display latency and does not qualify the lowest supported Mac, a ten-minute soak, or battery use.

A separate public-scroll-transaction experiment was rejected: paired control **33.2465 ms**, variant **35.6577 ms**, both failing 33 ms. It supplied no improvement and was not applied to production. Fixed sequential ordering also limits causal conclusions. [Control](zoom-offset-transaction-preparation/pair-compiled-001/control/native/performance.json) · [Variant](zoom-offset-transaction-preparation/pair-compiled-001/variant/native/performance.json). Earlier failed timing runs, heavy traces and callback-order experiments remain retained.

The 1b 96-suite cohort retained **11 NSTableView reentrancy, 1 range-truncation and 49 sandbox-extension warnings**. Captured table stacks lie in SwiftUI/AppKit row bookkeeping; the exact application trigger remains unresolved. Removing the fixture's forced layout call still reproduced the warnings. A separate public-AppKit pasteboard probe reproduced sandbox-extension warnings without DaBin, but does not attribute every warning or validate external file grants. No warning-resolution claim is made. [Warning inventory](store-final-warning-review.json) · [Table investigation](table-warning-probe/REPORT.md) · [Pasteboard control](pasteboard-scope-probe/run-001/result.json).

## Remaining acceptance and distribution

- Complete real task-card/detail/editor external drops and Plus hover/click/dismissal; preserve canonical VoiceUI failure until supported evidence resolves it.
- Pass the unchanged zoom budget with retained workloads/anchors. Measure repeatable launch, search, RAM, idle CPU and battery on the minimum supported Mac; separately qualify macOS 14 transcription and macOS 15 speaker separation.
- Exercise actual permission denial/retry, Mac audio plus microphone, playback routing, pause/resume, exactly-once save/recovery, quit phases, sleep/wake and device interruption. Synthetic PCM/offline speech and native silent-file playback do not cover live hardware.
- Complete physical display disconnection and clean sandboxed install/upgrade/recovery. The mixed-scale native drag fixture does not cover physical hotplug or every display configuration.
- Build/verify the exact current artifact, resolve Xcode account/signing availability, export and validate the Apple-signed app/helper/package, then separately verify TestFlight processing/availability.
- Refresh public privacy policy and materials for voice/model downloads and confirm final material parity. Support-form delivery remains deferred by the owner.

The last actual Apple export passed its staging checks but failed with Xcode **No Accounts** and no visible **Mac App Distribution** identity. No current signing retry or keychain change is established. Browser login alone does not fix that Xcode state. [Failed export003](../testflight-readiness-161-2026-11-09/distribution/export-003/result.json). The local draft remains `accepted: false`; neither unsigned archive preparation nor these tests establish production readiness, upload, review submission or approval.
