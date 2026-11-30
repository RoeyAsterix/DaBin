# DaBin code factoring and architecture review — 30 November 2026

**Historical checkpoint:** the four follow-up architecture areas below have since been implemented. See the [architecture completion report](../architecture-finish-2026-11-30/REPORT.md) for the final source, validation, fixes and qualification limits. The original findings and validation below are retained as history.

The code has useful service boundaries, and this review improved three specific areas where coordinators also owned policy. Navigation reconciliation, task-planning rules and versioned capture-payload edits now have explicit, testable owners. **All 14 selected native regression suites passed**, along with **72 Python tooling tests**. Larger coordinator and lifecycle work remains documented below; this is not a claim that every feature is fully factored or that every application flow was retested.

## Source and scope

The working tree already declared **0.4.108 (224)** before this request and contained later work than the previously delivered build 218. This review preserved that work and did not change the version, installed application, user archive or TestFlight. The pre-refactor working production fingerprint was `c9646c0f1f22b9c8b435126108f1858d0c5298a66dbb0792ce71b69612564fb2`; the tested result is **`27b36d112c5070d70bf89908d31cfa96485c7e23bd8eb1b99cfdee5bef5cfd1b`**, covering **321 production inputs**. Canonical inputs still exactly match the isolated test snapshot.

The audit covered composition/lifecycle, native window ownership, state/navigation, persistence/recovery, task planning, helper boundaries and build/QA tooling. It was not a line-by-line proof of every source file. The main app intentionally remains one Swift module; logical groups do not enforce dependency direction.

## Implemented improvements

| Area | Responsibility after refactoring | Why it helps |
| --- | --- | --- |
| Navigation | `AppState` collects live membership; immutable `NavigationReconciliation` in `NavigationHistory.swift` resolves history destinations and anchors. | Pure snapshot transformation no longer reaches into the store. Rename chains/cycles, deletion pruning, archived projects and detail-only anchors have direct contract coverage. |
| Task planning | `TaskPlanningPolicy` in `TaskPlanning.swift` owns recurrence successors/anchors and committed lifecycle/timer protection during edits. | Creation and editing have explicit entry points. Both edit paths share protection rules while retaining their intentional difference in manual Today ordering. `CaptureStore` retains admission, persistence, rollback and publication. |
| Versioned metadata | `CaptureSnapshotPayload.swift` owns typed reassignment/trash edits, checked object conversion, exact receipt encoding and field-exclusion comparison. | Project management, card management and recovery validation share one representation boundary. Three forced JSON-object casts were removed. Legacy optional fields and schema versions remain unchanged. Exact sorted-key `JSONEncoder` bytes remain distinct from `JSONSerialization` comparison bytes. |

`AppState.swift` decreased from 3,289 to 3,210 lines and `CaptureStore.swift` from 2,359 to 2,281. These counts describe moved responsibilities, not a quality target. No private coordinator state was widened merely to permit the extraction. The new helper is included in the generated Xcode project, and navigation/planning/payload files are assigned to their appropriate logical groups.

The [architecture guide](../../../native/ARCHITECTURE.md) and [debugging guide](../../../native/DEBUGGING.md) now describe the actual helper processes, launch behavior, schema versions, construction side effects, disposal ownership and new policy boundaries. One lifecycle assertion description was corrected to match its existing flag check; its condition did not change, and that suite was not newly executed here.

## Validation

An optimized **direct Release** test module compiled from all 259 non-entry-point production Swift files with warnings treated as errors. The native runner passed **14/14 selected suites**, reporting **2,298 top-level checks**. Recovery suites additionally execute child processes; their child assertions are not added again to this total.

| Suite | Reported checks | Result |
| --- | ---: | --- |
| TaskFocusTests | 82 | Passed |
| ArchiveStoreTests | 132 | Passed |
| TaskStateTests | 163 | Passed |
| TaskPlanningTests | 65 | Passed |
| CaptureActionTests | 31 | Passed |
| CaptureTaskConversionTests | 183 | Passed |
| SearchScopeStateTests | 183 | Passed |
| DayExportTests | 126 | Passed |
| WeeklyStateTests | 324 | Passed |
| ProjectManagementTests | 279 | Passed |
| CardManagementTests | 105 | Passed |
| ManagementRecoveryTests | 120 | Passed |
| BackupRestoreRecoveryTests | 369 | Passed |
| NavigationHistoryTests | 136 | Passed |

New coverage includes stale direct/detail edits after recurring-task completion, committed timer/lineage protection, manual-order behavior and restart; renamed/deleted history with exact note/capture/viewport identities; and legacy capture schema/content preservation, exact receipt bytes and overflow rejection. Existing regressions exercise project/card rollback, 16 interrupted management operations and interrupted additive backup restoration.

The first compile was blocked by the command sandbox preventing Xcode's SwiftUI macro plugin from starting. That failed report and log remain preserved. Retrying the same source and suites outside that command sandbox passed. Test deadlines were not relaxed; the compilation allowance was 600 seconds. Tests used fictional archives under a private fixture root; only copied wrapper temporary-directory expressions were adapted. Production temporary-file behavior was unchanged. This is not default-temp resource or battery qualification.

The deterministic Xcode-project check passed. The Python QA/preflight helper tests passed **72/72**. Final source matching and whitespace validation are recorded separately. No installed-app UI, Store signing, distribution upload, performance budget or physical cross-display claim follows from this targeted run.

## Remaining architecture work

1. **Lifecycle construction:** `TaskFocusCoordinator` installs observers and queues saved-countdown reconciliation during construction; `CornerController` also registers native notifications and Escape before `start`. The guides now state that contract accurately. A future explicit start seam needs tests of actual observer/timer/persistence effects, not flags alone.
2. **Presentation invalidation:** native layout/recording refresh observes whole-AppState changes through overlapping paths. Small Equatable derived inputs would let unrelated draft/status changes avoid unnecessary recomputation. This review did not measure or attribute a performance regression to these paths.
3. **Voice disposal:** normal production quit safely saves recording and awaits speech-helper shutdown in `AppDelegate`; direct `ApplicationCoordinator.shutdown` is a narrower contract. Consolidating asynchronous session disposal needs an active-recording/fake-helper regression before moving that ownership.
4. **Large coordinators and enforcement:** `AppState`, `CaptureStore` and `CornerController` still span many features. Continue extracting cohesive rules when changing those features. A future strict-concurrency audit and dependency checks can strengthen the current Swift 5/warnings-as-errors baseline before introducing separate app modules or changing language mode.

The detailed findings and code locations are in the [audit](/Users/roeylibfeld/Documents/ChatGPT/DaBin/output/qa/modularity-2026-11-30/audit.json). These are maintenance findings, not demonstrated normal-user crashes. File length alone was not treated as a defect.

## Evidence

- [Final native receipt](/Users/roeylibfeld/Documents/ChatGPT/DaBin/output/qa/modularity-2026-11-30/native-regression-02.json)
- [Preserved native logs](/Users/roeylibfeld/Documents/ChatGPT/DaBin/output/qa/modularity-2026-11-30/native-logs)
- [Tooling checks](/Users/roeylibfeld/Documents/ChatGPT/DaBin/output/qa/modularity-2026-11-30/tooling-checks.json)
- [Working baseline](/Users/roeylibfeld/Documents/ChatGPT/DaBin/output/qa/modularity-2026-11-30/working-baseline.json) and [tested inventory](/Users/roeylibfeld/Documents/ChatGPT/DaBin/output/qa/modularity-2026-11-30/source-snapshot.json)

Exact preimages are retained under `/private/tmp/dabin-modularity-preimages-20261130`. No commit, push, installation or submission was performed in this review.
