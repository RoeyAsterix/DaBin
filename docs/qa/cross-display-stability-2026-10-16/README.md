# Cross-display stability and draft durability

Candidate **0.4.76 (132)** built successfully from the reviewed production freeze. The latest frozen Release run passed **6/7 requested suites** and remains **failed** because preview-reading timing exceeds both unchanged limits. The original reported whole-app quit remains **unreproduced and unexplained**. These results support the specific repairs below; they do not establish complete stability or release acceptance.

The installed app remains **0.4.75 (130)**. This campaign performed **no installation, push, release signing or submission**. The user requested that commits remain local. [verification.json](verification.json) contains curated results, exact fingerprints, source-report hashes and build receipts without machine-specific paths or personal data.

## Results and source boundaries

The initial full Release run, `20261016T103417447718Z-direct`, recorded **130/143 passed, 12 failed and one timed out**, with unchanged inputs. It is retained as a failed historical run. Subsequent focused passes apply to their own recorded snapshots; they are not combined into a new full-suite pass count. A full registry run against the final source has not been performed.

The final focused run, `20261016T125441674701Z-direct`, recorded unchanged source fingerprint `330d90bf6410aab5ab98cbc32dd1bf1c277c0ef231f977940a899b3dd3530812`:

| Requested suite | Result | Scope |
| --- | --- | --- |
| WindowDraftDurabilityTests | PASS, 35 parent checks | Seven owned UI-process SIGKILL boundaries, two fresh recoveries, originals/sentinels, failed-write retry and unchanged-interaction no-write checks |
| WindowResizeInteractionTests | PASS, 67 checks | Native movement/resize, lost release, stale events, cancellation and shutdown; two displays attached |
| CaptureDetailNavigationTests | PASS, 1,194 checks | Complete text, navigation, fixed controls, draft resumption and actions |
| PreviewZoomOwnershipTests | PASS, 287 checks | Native models, queued production-handler policy, frame/coupling/retry ownership; physical gesture delivery remains unverified |
| ExtendedMediaInteractionTests | PASS, 112 checks; completion verified | Native reader reuse/selection/scroll, complete 128 KiB text and four coupled resize factors within 2 pt, PDF command/anchors, corrupt-video Retry/missing-file handling and Quick Look |
| CrossDisplayStabilityTests | PASS, 8,234 checks; completion verified | 24 native header/chrome moves between 1×/2× displays, populated image task, Pause/active sign states, pixels, ownership and archive integrity |
| PreviewReadingPerformanceTests | FAIL, 150 total checks | Only two recorded failures: input-to-layout and active zoom run-loop timing; no recorded functional/anchor failure |

Earlier run `20261016T121324812726Z-direct` passed all seven requested lifecycle suites, including **153** backing-scale, **146** workspace-input and **54** zoom-state checks. Run `20261016T124354536775Z-direct` passed **9/12** and repeated these passes plus **113** actual local-video checks; its remaining reader-anchor failure was repaired and passes in the final run above. These earlier snapshots remain separately identified in the verification record.

Offline Python validation passed **75 Tests + 42 scripts = 117 tests**. Generated-project consistency and whitespace checks passed. The final verification compared **170 shared production inputs** across the final QA receipt, production freeze and built app. They match production fingerprint `c0b0271749f246ea5f04194090a8da1cbdf7f11c52c6a07fc79847efb88048f1`. Current canvas SHA-256 is `47306f054ff5f491429fc9149e4a9860371821b216c7fe4b06aba6202a3d9cbe`.

## Reproduced defects and bounded repairs

- **Artwork layer ownership:** the previous core fails the new sentinel regression by changing foreign/native backing layers. Character, sign and reminder renderers now update only owned artwork, skip identical scales and use finite fallbacks. Layout containment avoids flushing descendant AppKit layout from an ancestor.
- **Window interaction completion:** a lost release left chrome drag active. Completion now clears header/chrome sessions. The existing gesture timer also releases missed corner resize events, persists geometry and unblocks navigation; normal completion, display cancellation and shutdown invalidate it. No extra idle timer was added.
- **Draft crash boundary:** the preceding core loses an immediate note edit/destination at a real owned-process SIGKILL boundary. Dirty state is marked before the 150 ms debounce; drag/resize begins synchronously flush pending changes only. Failed writes remain retryable. Successful saves/cancellations synchronously persist cleared recovery state, avoiding stale composer/checklist resurrection. Duplicate scratchpad publications do not trigger writes. This is process-crash recovery coverage, not power-loss certification.
- **Workspace input ownership:** an activated fixture proved AppKit's expansive `visibleRect` extended beyond a document's bounds and claimed outside gestures. Matching now intersects each surface's bounds while still visiting eligible descendants. The native activation/key-window preconditions and inside/horizontal ownership assertions remain strict.
- **Text reading/geometry:** fixes preserve the initial top inset, full-text/native-view identity, selection and stable logical reading anchors, while avoiding redundant layout. A native trace and old-core regression demonstrated reflow happened before the representable captured the anchor, despite a reachable target origin. The final four-factor coupled-resize regression retains the original **2 pt** tolerance and passes.
- **Native PDF state:** public PDFKit `zoomIn(nil)` changed native scale while shared scale stayed stale. A guarded synchronous scale-change observer now adopts native custom scale once. Existing deferred Fit reporting remains, avoiding publication during AppKit layout. Public-command, wheel, native/shared state and coupled-resize anchor checks pass.
- **Video linkage:** mounting SwiftUI video reproduced a native superclass-demangling abort when AVKit was missing. Explicit `-framework AVKit` on the same diagnostic removed the abort; direct app, QA and generated Xcode build paths now link it. Valid-MOV tests had masked this by referencing `AVPlayerView` directly. No asset-loading workaround was required.

Several failures were fixture faults rather than production defects: obsolete logo-drag/content-first geometry/container assumptions, helper-window activation, and fixed-scale expectations while Fit legitimately recalculates. A corrupt native video item failed in **0.076 s** and the canvas already exposed Retry/Open; its test now checks public accessibility text, the exact failure message and both actions within the unchanged **100 × 50 ms** bound. Retry, explicit Open, missing-file and original-byte assertions remain.

The former synthetic pinch sent directly to `PDFView` was not a valid native pinch test: runtime inspection showed its method inherited `NSResponder`, while the internal scroll view owns magnification. Public PDF commands verify native/shared synchronization; **physical off-center trackpad pinch remains an explicit manual gate**. Likewise, the video fixture verifies actual production players, decoded frames and transport APIs for two components × two MOVs, but recorded zero named native Play/Pause accessibility-button activations. It does not certify physical controls, audio, slider dragging, AirPlay, PiP or decoder variants.

## Performance and open acceptance gates

| Profile | Input-to-layout p95 (limit 50 ms) | Active zoom run-loop p95 (limit 33 ms) | Duration/source |
| --- | --- | --- | --- |
| Final preview reading | **105.936 ms — FAIL** | **69.954 ms — FAIL** | 30.845 s, final run above; 150 total checks |
| Latest workspace zoom profile | 36.120 ms | **50.128 ms — FAIL** | 30.004 s, `20261016T124354536775Z-direct`; earlier canvas `30b08bf2…`, not the final canvas |

The final reader measured RSS **146,210,816 bytes peak**, **143,998,976 bytes settled**, **28,999,680 bytes settled growth**, and active workload CPU **13.6807% of one core**. RSS is not sampled physical footprint; active CPU is not idle or battery measurement. The **600-second run was not performed** for this candidate. No timing budget was relaxed. Existing [resource budgets and repeatable procedures](../full-local-qa-2026-10-15/harness/performance-harness/README.txt) remain applicable. Historical build-130 ten-minute p95 **53.3607 ms** and cold long-document search **1,117.002 ms** remain separate open observations.

The available host is M5 Pro/48 GiB/macOS 26.6.2 with a 1× external and 2× built-in display. Remaining gates include:

- The user's original whole-app quit: no causal crash stack or equivalent reproduction ties it to the repaired narrower faults. Synthetic crossings and recovery tests do not prove that original termination fixed.
- Real held mouse drags/releases, full native monitor/event delivery, off-center PDF trackpad pinch with coupling off/on and display-edge movement, and VoiceOver. Command/synthetic policy checks are not physical input acceptance.
- Sleep/wake and physical display unplug/reconnect; simulated notifications do not certify them.
- M1/8 GiB/macOS 14, controlled battery/energy and long-duration testing, idle CPU, signed-product launch budgets, and unchanged 50/33 ms timing plus an identified current 600-second workload.
- Distribution signing, sandbox entitlement enforcement, installation and App Store acceptance. Direct native/ad hoc executables do not verify these boundaries.

## Build and repeatable verification

The ARM64 Release app **0.4.76 (132)** built successfully with AVKit linkage, embedded updater and strict signature verification on a clean copy. Signing is **ad hoc**; distribution validation is false. Exact executable hashes are in [verification.json](verification.json). No installed app was replaced.

From `native`, with an unlocked desktop and serial native execution:

```sh
python3 -B -m unittest discover -s scripts -p 'test_*.py'
python3 -B -m unittest discover -s Tests -p 'test_*.py'
python3 -B scripts/generate_project.py --check
python3 -B scripts/run_qa.py --configuration Release --distribution direct --timeout 720
DABIN_ZOOM_PERFORMANCE_SECONDS=600 python3 -B scripts/run_qa.py --configuration Release --distribution direct --timeout 900 --only WorkspaceZoomPerformanceTests
DABIN_SIGNING_IDENTITY=- python3 -B scripts/build_app.py --configuration Release
```

Retain strict completion markers, source hashes and failed receipts. Give future synthetic renders new `DABIN_*_QA_OUTPUT` directories; do not overwrite historical evidence or profile alongside acceptance runs. Archives, preferences, pasteboards and windows used by these regressions are isolated fictional fixtures. They do not modify the personal archive, general clipboard or installed process. This folder contains curated scalar evidence only; raw private installed-process logs/samples, personal archives and `private-installed*` files remain excluded.
