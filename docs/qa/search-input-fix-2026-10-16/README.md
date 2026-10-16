# Search input and required build check

**DaBin 0.4.78 (134) is built, installed and normally relaunched. Final Search verification passes.** The final unchanged-source Release run passes **3/3 selected suites**: Search input **234**, Search window **109** and Header **2,509** checks. Direct testing of the installed app also retains rapid typing after Search entry and repeated Command-K, with live results updating correctly. Build 133 is superseded.

The installed executable hash and Info.plist match the build receipt. The previous application is backed up, and the updated app is left open. [verification.json](verification.json) preserves the final QA, build, installation and direct-input verification scalars. No Git push, Apple distribution signing or submission was performed. These focused results do not close the separate performance or production-readiness gates.

## Repairs and ongoing check

An explicit Search focus request now remains pending when its native field or panel is not ready for keyboard ownership. Native key-window readiness and layout complete that same request after mounting. Fulfilled requests stop retrying; route, tutorial and modal/sheet guards prevent inappropriate focus changes. Ordinary layout and later key-window changes preserve another editor's focus after fulfillment. There is **no idle timer or polling loop**.

A competing SwiftUI task previously blurred and refocused the field asynchronously. It could interrupt immediate typing after Command-K. That task is removed; the normal focused binding and route behavior remain. Rapid-entry regressions cover **0, 1 and 10 ms** timing cases, alongside delayed native readiness and unrelated-editor focus preservation.

Every local Debug or Release build now runs canonical `SearchInputTests` before app compilation. It requires a new invocation-specific report, completed native checks and the exact current source snapshot. Failure, incomplete completion or changed inputs block the build while preserving the previous app output. Compiled code may be cached; the native typing test runs every time. The build receipt retains its QA fingerprint and report checksum. An unlocked, logged-in macOS GUI session is required. This mandatory check supplements broader QA before installation.

The Header fixture now uses the actual `DailyCaptureHostingView`, with its private export controller injected **at initial construction**. Every geometry/focus assertion, native size and export assertion is retained. This avoids both omitting the production focus owner and constructing a live export dependency before test injection.

## Final evidence

[Final native report](../../../native/build/qa/runs/20261016T134548053645Z-direct/report.json), run `20261016T134548053645Z-direct`, records Release/direct, `arm64-apple-macosx14.0`, unchanged inputs and **3/3 passed**:

| Suite | Result | Coverage |
| --- | --- | --- |
| SearchInputTests | **234 passed**, completion verified | Actual native clicks and character entry; exact fictional matches; replacement, Backspace, Return, clear and paste; detail/Back; workspace scale, attached-display movement, other key-window reentry, immediate/animated reopening, deferred hidden-panel focus, unrelated-editor preservation and rapid input |
| SearchWindowTests | **109 passed** | Native matching, routing, date paging, filters, note editing, recycling, rendering and bounded benchmark; strict native keyboard verification |
| HeaderInteractionTests | **2,509 passed** | Production host, native labeled-header geometry, accessibility and interaction; strict focus and shortcut recorder checks; private export injection |

Final QA input fingerprint:

```text
ee697890ad729faf7c80be137f0dc5ade8fe0fc9a630944903fd7b4efb765aca
```

The [mandatory build gate](../../../native/build/qa/runs/20261016T134251551511Z-direct/report.json) separately passes all **234 Search input checks**. The [Release build receipt](../../../native/build/build-receipt.json) records 0.4.78 (134), strict signature verification on a clean copy and these identities:

| Identity | SHA-256 |
| --- | --- |
| Build input fingerprint | `4bb0a59e8792830de43a11d7dafd25cac5a96834d5e56b94802e5846c5fe2930` |
| Main executable | `3e5eb821840faed6b3405d32b2c6fb8938f1e0fb37b22ec1c299f15d3676b9b5` |

**170 shared QA/build inputs match.** QA and build fingerprints cover different inventories and are not interchangeable executable hashes. Offline validation passes **82 Python Tests + 42 script tests = 124 tests**; generated-project consistency and whitespace checks pass.

Post-install direct computer-control testing verifies immediate typing after the Search button, Clear followed by Command-K and rapid typing, repeated Command-K with selection replacement, and live result updates. Complete fictional query strings are retained; the original query was restored afterward. No private UI content or raw accessibility output is included here.

## Retained failures and source boundaries

- Initial installed-build-130 UI observations accepted typing, and an expanded **198-check** pre-change test passed. Those observations alone did not consistently reproduce the user's original symptom.
- [Deferred-focus comparison](../../../native/build/qa/runs/20261016T132717532930Z-direct/report.json): the same current deferred-readiness test fails at check 12 against exact build-132 `DailyCaptureView.swift` source, SHA-256 `f8858c3ff3762f6a291d251af73ed367a3e077c07cf13671a9c689b06eef86c4`. The original request fails to focus the mounted editor when the hidden panel later becomes key. Inputs are unchanged; exit code is 1 with no successful completion marker.
- [Earlier build-133 focus run](../../../native/build/qa/runs/20261016T132229533484Z-direct/report.json): **216/109/2,509** selected checks pass, but slower typing did not expose the later direct installed-app rapid-entry failure. It is not the final acceptance record.
- [Rapid-input baseline](../../../native/build/qa/runs/20261016T133431087066Z-direct/report.json): build-133 source loses the query editor after the first immediate character following Command-K; the complete intended query is absent. The test fails at check 10 with unchanged inputs. Removing the competing SwiftUI focus task addresses this reproduced path.
- [Initial candidate-134 run](../../../native/build/qa/runs/20261016T133510569527Z-direct/report.json): **2/3 passed** (Search input 234 and Search window 109); Header failed because its bare hosting fixture omitted the production focus owner. The failed record remains.
- [Interrupted intermediate Header run](../../../native/build/qa/runs/20261016T134033722364Z-direct/report.json): intentionally stopped to inject the private export controller before host construction. It is failed/incomplete and excluded from successful evidence. The final three-suite run above tests the corrected fixture and unchanged final production inputs.

These bounded comparisons establish specific focus repairs, not a claim that every Search failure or app defect is resolved. No new full-registry pass is claimed. Minimum-Mac, physical-input variants, battery, distribution and existing timing gates retain the separate scope and unresolved limits in the [cross-display stability report](../cross-display-stability-2026-10-16/README.md). Historical global-date Search evidence is preserved. Native fixtures use temporary fictional archives and private named pasteboards rather than personal captures or the general clipboard.

## Repeatable checks

From `native`, run native GUI tests serially in an unlocked desktop session:

```sh
DABIN_SEARCH_QA_DIR=build/qa/search-input-fix/search-window python3 -B scripts/run_qa.py --configuration Release --distribution direct --only SearchInputTests --only SearchWindowTests --only HeaderInteractionTests
python3 -B -m unittest discover -s Tests -p 'test_*.py'
python3 -B -m unittest discover -s scripts -p 'test_*.py'
```

`python3 -B scripts/build_app.py --configuration Release` automatically runs the required isolated Search input check before building. Installation remains a separate operation.
