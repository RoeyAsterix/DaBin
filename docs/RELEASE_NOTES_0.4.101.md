# DaBin 0.4.101 (157)

**Source release candidate — qualification and local delivery are tracked in the [repair report](qa/repair-157-2026-11-03/REPORT.txt).** These notes describe the source changes and do not establish a released binary or App Store approval.

- Native content dragging separates click replay from drag tracking, preserves the original press and hands input to AppKit before deferred session callbacks. The native session keeps ownership while card surfaces disappear and return. Selection, text editing, completion and menus retain independent actions.
- Projects route Select All through the focused card row while native text editors retain their own selection. Exact restoration regressions check native row edges and the complete ordered set after filtering and resizing.
- Supported document previews use actual native magnification with stable logical content bounds. Reset returns to the native document presentation; scrolling remains available. PDF previews receive their initial viewport before document fitting. Generic document page-fit is not promised.
- Image previews reuse a decoded region during small pans and further zooming when its pixels are sufficient. Owned region copies do not keep an oversized crop backing alive. Native 100% image resolution is preserved; the first decode of a very large PNG can still have a substantial temporary memory peak.
- Long-text search prepares matching content first and defers richer excerpt work until requested. Complete large-document backing is reused within the existing cache limits. Archive projections reuse unchanged text within bounded caches while retaining file validation, coordinated saves and recovery.
- Continuous workspace and preview resizing coalesces queued frames and rejects stale requests after context changes. Text readers skip an anchor adjustment only when the actual native anchor is already correct; detail views avoid observing zoom changes unrelated to their content.
- Notes keep Undo and Redo separately accessible beside formatting controls. Regressions exercise editing operations and compact/wide geometry.

Existing selection, bulk Copy/Export/Archive/Delete, search, task controls, original-file access, preview pan/full screen/zoom-disable and local storage remain part of the required regression scope.

Validation is still in progress. Previous failed timing, keyboard, drag and visual checks remain recorded. Live PDF evidence and a separate Quick Look glyph-magnification probe have limited source scopes; final production selection/hit testing, reset and physical input need their own receipts. The unchanged 50 ms input and 33 ms runloop limits are not waived. Public-framework warning reproductions do not prove every DaBin warning harmless.

Testing uses an M5 Pro Mac with 48 GiB memory and macOS 27.0.1. It does not qualify M1 Air / 8 GiB / macOS 14, physical multiple-display transitions, sleep/wake or controlled battery use. Final Direct, Store, resource, package, local installation and Apple outcomes belong to the repair report. At preparation, the last verified local build was **0.4.100 (156)** and the last recorded TestFlight version **0.4.97 (153)**. No build 157 upload or public submission is implied.
