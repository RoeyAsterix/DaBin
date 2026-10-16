Current-source long-text diagnostic (prepared only; no native run yet)

This directory contains test harness only. It does not restore historical production optimizations. LongTextResourceProbe.swift is byte-identical to the historical 119 fixture; run_probe.py binds it to a newly validated current-source QA core through ../performance-harness/release_performance.py.

Run from complete-local-qa-2026-10-12. Replace CORE and OUTPUT with absolute paths returned by the current QA run and a fresh external evidence directory:

python3 -B long-text-diagnostic/run_probe.py --native "$PWD/working/native" --core "$CORE" --output "$OUTPUT"

That default command only verifies the core/input fingerprints and records the compile plan. Only after the coordinator grants the exclusive native slot, use a different fresh output directory and append --compile-run. The compile deadline remains 180 seconds; the directly owned probe deadline remains 300 seconds. No other native QA or benchmark may overlap the measurement.

The unchanged fixture creates 256 synthetic captures: 192 extracted documents and 64 original-text notes, 48,000/80,000/112,000/144,000 characters, 26,569,156 UTF-8 bytes total. It uses no CaptureStore, persistent archive, settings, clipboard, screenshot watcher, AppKit window or personal data. Corpus SHA256 is 3309156bce3a47c49449d27d07d076615efd651c2b9d2205af2574031dced837. Six queries repeat three times; the Swift fixture verifies exact UUID sets and the adapted wrapper requires all 18 results, exact query order, exact match counts, record counts, sizes and corpus SHA. Native compiler/SDK, module and current source plus external harness/probe hashes are checked before/after.

This is a model-only diagnostic, not release acceptance. It reports query wall/CPU time and sampled resident/physical footprint. Samples may miss transient peaks; retained allocator pages after release do not establish a leak. It does not cover app launch, card rendering, input latency, physical wake/display changes or battery use. Do not replace the unchanged 5k/10k acceptance resource corpus with this fixture.

historical-baseline119.json preserves the original evidence verbatim in named fields: first absent query 347.5085 ms, Hebrew rounds about 1.05-1.08 s, 7.301445 query CPU seconds, 30,392,344-byte first-search footprint growth. Those values are not measurements of current 123. Compare exact fixture identity and report current host/conditions before interpreting future differences; old production changes remain canceled.

External files and provenance are pinned in adaptation-manifest.json; external-adaptation.patch shows the wrapper-only changes. The 57 unrelated resource-harness offline controls already passed in root's run. This preparation checked Python syntax and exact donor-probe/hash parity only, without launching a compiler or probe.
