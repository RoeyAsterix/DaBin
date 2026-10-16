# Permanent search in Day and Week

**DaBin 0.4.79 (135) is built, installed and normally relaunched, with the full search field permanently visible in Day and Week.** Final Release acceptance passes **4/4 selected native suites** with unchanged inputs. Direct testing of the installed app confirms rapid typing, live results and Back restoration from both timelines. The previous build-134 application backup is retained; DaBin is left open in Week with its search field visible and the original global query restored. [verification.json](verification.json) records the curated evidence. No Git push or distribution submission was performed.

The field searches everything saved in DaBin. Day, Week, project and type context do not silently limit a fresh query. Deliberate Search filters remain available after entry. The same native field survives the first typed character and transition into Search, so immediate typing retains every character. Back restores the originating calendar context and permanent field. Day, Week and Search omit the redundant launch-search icon; other routes retain their existing entry. The product requirement is recorded in the [README](../../../README.md).

## Final verification

The [final native report](../../../native/build/qa/runs/20261016T140321664941Z-direct/report.json), run `20261016T140321664941Z-direct`, records **4/4 passed**, Release/direct, `arm64-apple-macosx14.0`, and `sourceChangedDuringRun: false`:

| Suite | Result |
| --- | --- |
| SearchInputTests | **597 passed**, completion verified |
| HeaderInteractionTests | **2,613 passed** |
| SearchWindowTests | **109 passed**, native keyboard verification passed |
| WeeklyWindowTests | **Passed** |

The installed Info.plist and executable match the build receipt and frozen inputs. **170 shared QA/build inputs match.** These fingerprints cover different inventories and are not interchangeable:

| Identity | SHA-256 |
| --- | --- |
| Final native QA inputs | `8e63dc3e8cc3e73339a05116eee5e0d861d771aab5d348f451dbabb5bbaf5ab8` |
| Build inputs | `984767ecf8c7a29374f4f1a0163e7274c00528b91b92d7c57377e806fe684ed9` |
| Installed main executable | `2fc457c241b7c6811dabd15225d92adcd3d44faf5ee680f00e3bee993518ddfa` |

The separate [required build-gate report](../../../native/build/qa/runs/20261016T140224375179Z-direct/report.json), run `20261016T140224375179Z-direct`, also records **SearchInputTests: 597 passed**, exit 0, verified completion and unchanged inputs.

Coverage uses production native fields, window hit testing and character entry against a fictional temporary archive. It includes permanent Day/Week fields; rapid direct typing at 0, 1 and 10 ms; exact global matches; editing and private paste; calendar/detail Back; workspace scale, display movement and key-window reentry; and immediate/animated reopening. No general clipboard or personal archive is needed. Native QA input fingerprint:

```text
f76623d51c9bb529b1c54cca514c6fddc701f4fbb54aa522f6d2b755de5241d3
```

Header regressions require the real field in Day and Week at 320×430, 380×430, 380×560 and 760×760. They verify one visible native query field, usable geometry, its actual hit recipient, remaining controls and no duplicate search icon. Existing compact Inbox, Tasks and Projects assertions remain.

Post-install computer-control checks confirm the full Day field is visible before typing without a duplicate icon. Clicking it and rapidly entering the complete probe opens Search without lost characters; Back preserves the date and field. Week likewise exposes the field before typing, retains the complete rapid probe, supports Clear and live results, and restores its selected dates and permanent field through Back. The original global query was restored after testing.

Offline verification passes **82 Python Tests + 42 script tests = 124 tests**. Generated-project consistency and whitespace checks pass. The [mandatory native Search gate](../search-input-fix-2026-10-16/README.md) continues to run before every local Debug or Release build.

## Retained failed comparisons

- [Build-134 comparison](../../../native/build/qa/runs/20261016T135715286950Z-direct/report.json): the new test fails at code 87 because Day/Week has no mounted native query field. The run has unchanged inputs and no successful completion marker.
- [Initial candidate-135 gate](../../../native/build/qa/runs/20261016T135805856553Z-direct/report.json): failed at code 164 because the fixture resized Week without invoking the real resize-start callback. Week's pending opening animation then changed the requested native size. The fixture now calls `appFrame.onResizeStarted` before resizing, matching user resize behavior and canceling that animation. The original native-size assertions remain; the corrected 597-check gate passes.

These focused results do not certify the full app, distribution signing or App Store acceptance. Existing timing, minimum-supported-Mac, broader physical-input and production-readiness limits remain open in the [cross-display stability report](../cross-display-stability-2026-10-16/README.md). No new full-registry pass is claimed.
