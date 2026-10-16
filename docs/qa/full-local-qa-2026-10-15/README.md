# Local QA evidence — DaBin 0.4.75 (130)

The campaign completed on **15 October 2026**. Source and documentation publication follows on **16 October**. Start with the [report](REPORT.txt) and [structured results](SUMMARY.json).

## Results and limits

- **137/138 native suites combined:** [135-pass full run](final-comprehensive-run/report.json) plus [two corrected test-fixture reruns](fixture-rerun/report.json), with unchanged production/runtime resources. This was not one clean full-suite pass. The [original full log](final-full-suite.log) and [rerun log](fixture-label-rerun.log) preserve failures and repairs.
- [Zoom](zoom-release/performance.json): input-to-layout p95 passes at40.104ms; steady timing fails at53.361ms against33ms. Thresholds were not relaxed.
- [Resources](resources/report.json): all24 numeric gates pass on the measured M5 Pro/48GiB, with all22 native completion receipts included. Hardware/conditions and battery qualification remain `NOT_VERIFIED`.
- [Long-text search](long-text/report.json): exact18 query results pass; first cold query takes1.117s. [Large media](large-media/report.json) passes15/17 automated cases; representative [visible PDF observation](pdf-visible-manual/private-visual-observation.json) does not erase failed initial snapshot assertions. Visible DOCX/RTF remains unverified.
- [Supplemental](supplemental/report.json) retains its original failed setup result. Corrected metadata/Python and sandbox reruns, Store logs and Xcode results support the reconciled counts. [All8 actual native picker cases](picker-smoke/evidence/result.json) pass.
- [Build](local-build-receipt-130.json), [installation](installed-receipt-130.json) and [reconciliation](candidate-reconciliation-130.json) record the local Release candidate, signatures, app/helper bytes, preserved preferences,701-file prelaunch preservation and manual robot access.

## Provenance and privacy

[EVIDENCE_INDEX.json](EVIDENCE_INDEX.json) lists original local-byte hashes and published-byte hashes. Local home/workspace paths in published text are normalized; synthetic PNGs are unchanged. `SUMMARY.json.evidenceSHA256` describes the original local files, so use the index to verify published normalized copies.

The personal backup inventory is **local only** because it contains capture filenames. Its aggregate preservation result, file count and digest are recorded without publishing those filenames. No personal archive, signing key, generated app, compiler cache or test database is included.

Frozen-byte statements refer to delivery verification at QA close. Later README, release-note and publication documentation edits do not change tested production/runtime resource bytes. The report's no-push/no-upload statements are historical QA-close facts; [publication.json](publication.json) records the subsequent source/documentation scope. Apple upload and binary distribution are separate.

Native suites historically write some synthetic reports/renders into date-named QA directories. This source sync includes refreshed tracked fixture outputs at those legacy paths; the previous Git commit retains their earlier bytes. Their path/date is not a claim of a new historical certification. The frozen current run and evidence above identify this campaign.

## Repeatability

The normal registered suite runner is `native/scripts/run_qa.py` and its shared inventory includes all138 suites. It requires an unlocked Mac. The [archived resource harness](harness/performance-harness/README.txt), [budgets](harness/performance-harness/Config/ReleasePerformanceBudgets.json), [long-text probe](harness/long-text-diagnostic/README.txt), and [large-media probe](harness/large-media-diagnostic/run_diagnostic.py) retain the diagnostic sources used outside the product checkout.

Pass an explicit current `--native` directory and verified Release core/cache when using archived harnesses; historical default paths are provenance rather than portable defaults. Use fresh private temporary output paths and serialize native/compiler/resource work. Re-running on different hardware is a new measurement; it must not replace retained failures or qualify the reference Mac/battery gates without the prescribed conditions.
