# DaBin 0.4.108 (181) internal TestFlight release

App Store Connect showed **Testing** for build 181 in the Personal Testing group on 14 November 2026 at 22:21 UTC. The English (U.S.) tester notes matched the saved copy after reload. This release supports Apple silicon Macs running macOS 14 or later. Classic is the default for a fresh install. Testers can choose Bubble in **Settings → Appearance → Workspace style**. [Tester notes](What-to-Test.txt) · [Release verification](release-verification.json)

Build 181 fixes the first Escape press being consumed when Manage Projects opens a second time, and keeps archived tasks out of both attachment pickers and the drop handler. Preview metadata writes preserve the last saved state on failure. An unsuccessful reMarkable folder change preserves the existing connection. Pinning and unpinning search results reuses the existing search results, and the prompt fits the 380-point workspace.

Nine Store Release suites passed in Classic. They covered project management, a project with 1,000 captures, task attachments, previews, reMarkable imports, keyboard search, search filters, zoom and appearance. With Bubble selected, 329 project-management checks and 354 preview checks passed. Seven additional checks verified that pointer clicks on the actual Settings picker switched styles and that each selection persisted. [Results by suite](release-verification.json)

The preceding local campaign used the same product sources, with build number 180 in the bundle metadata. It passed 166 of 167 native suites. The durability test passed 8,586 assertions, including recovery across four forced process exits and 25 restarts. Native drag tests verified text, a link, a file and a mixed selection across eight transfers.

The remaining timing failure occurred during ten minutes of sustained Bubble zoom with 5,000 records. The 95th-percentile steady run-loop interval was **34.54 ms** against a **33 ms** target. Input-to-layout time was **25.48 ms** against a **50 ms** target. The build 181 tests covered functional zoom. The ten-minute workload on the 8 GB M1 reference Mac and physical trackpad testing remain open.

The manifest records SHA-256 hashes for 270 release inputs under `native/`. The separate Store property list records the internal Bubble capability used for this archive. The signed package handed to Apple matched the archive payload, including the main executable, voice helper and their debug symbols. [Build manifest](build-inputs.json) · [Store property list](Store-Info.plist) · [Package checksum](release-verification.json)
