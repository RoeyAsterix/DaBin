# Search usability and native list diagnostics

DaBin’s Release keyboard suite passed 1,585 checks and logged 15 AppKit table reentrancy warnings on macOS 27.0.1. It exercised the permanent search field, query changes, native editing, Back, reopen, and cross-display movement. The follow-up used the same compiled production module and six fictional results. [Measurements and stack frames](evidence.json)

## What triggers the warning

An offscreen production Search view produced 25 warnings during 150 query updates. The native row count matched the expected results after every update. A standalone SwiftUI List produced the same 25 warnings with the same sequence of 36 native stack frames. SwiftUI applied its row diff, then AppKit tried to keep the top row stable while its row-height cache was already calculating the table height. Both panels used ordinary runloop layout and stayed inactive throughout. The stack recorder observed this path independently of accessibility-tree traversal, keyboard events, and DaBin’s viewport code.

Disabling animations, keeping a constant List identity, removing the extra row ID or scroll reader, changing the List initializer or styling, and using uniformly shaped cards each produced all 25 warnings. Recreating the List when switching between empty and nonempty searches removed warnings in the Clear/retype script. It still produced 25 when one nonempty query broadened to six results. Recreating it for every query replaced the native table 99 times across 100 updates. DaBin retains native list identity for scrolling, keyboard navigation and accessibility.

The recurring diagnostic remains open for Apple framework follow-up. The full keyboard run recorded the warning text. The 50 matching stacks came from the two controlled natural-runloop fixtures. [Control results and shared stack](evidence.json)

## Reproduce without DaBin

On an arm64 Mac with Xcode installed, run these commands in this directory. The program opens a transparent, nonactivating panel, changes the query, and checks all 40 native row counts. On the tested Mac it produced ten warnings without diagnostic instrumentation. [Standalone Swift source](NativeListSearchRepro.swift)

```sh
xcrun swiftc -parse-as-library NativeListSearchRepro.swift -o /tmp/NativeListSearchRepro
/tmp/NativeListSearchRepro
```

## Shelf and search performance

On the same Mac, two back-to-back Release runs queried a 5,000-capture fictional archive after 30 pins and unpins. Each read returned all 295 expected matches. Median search-result read time fell from **29.86 ms to 0.0049 ms**. The 95th percentile fell from **34.16 ms to 0.0076 ms**. These measurements cover reading the results after the pin write completes. Disk persistence and rendering were outside the timed interval.

The new scoped-search regression failed on the previous binary when pinning discarded both search caches. The corrected code passed all 156 scoped-search checks in Debug and Release, including pending note edits, saved notes, and renamed snippets. [Benchmark and test results](evidence.json)
