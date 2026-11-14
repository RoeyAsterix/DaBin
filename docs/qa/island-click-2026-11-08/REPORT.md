# Island robot activation — 8 November 2026

Candidate: **0.4.102 (158)**, including the pending task-comments redesign. Installed baseline at the start: **0.4.101 (157)**.

## Changes and evidence

- `RobotView` no longer rejects a delivered click just because AppKit labels it a second or third click. Opening requires a presented robot in a visible native window; queued duplicate events after opening are ignored. Mouse, keyboard, accessibility and context-menu opening share this path.
- `CornerController` gives only the camera-island robot status-bar window level. Its side perches overlap the menu-bar strip, where an ordinary floating panel can lose clicks. Corner robots and the workspace remain floating. The robot panel requests mouse-movement events, and reveal uses the supplied pointer sample consistently.
- The project sign adds a separate input region beside the existing body target. Its rendered plate remains usable during attachment animation. The encompassing hover rectangle is not used as a broad input rectangle; camera hardware, stage margins and intervening gaps remain excluded.
- The saved-item sign accepts its visible rounded plaque, including its rendered transform. The shared mouse/accessibility activation path deduplicates a presentation and resets for a new receipt/presentation.
- No new global input monitor, permission, polling timer, storage schema or background service was added. Timer-alarm acknowledgement behavior is unchanged.

These are concrete code defects and native regression evidence; they do not establish that every intermittent click the user observed had the same cause.

## Qualification

Initial source: six Release robot suites passed **1,643 checks** (`robot-regressions-attempt1.json`). The native window test detected **one actual notched display**, verified its island level above the menu bar, and kept the ordinary board/corner levels unchanged. Native `NSWindow.sendEvent` tests cover first-delivered click counts 2/3 and Close → reveal → open. Direct destination/drop fixtures also cover seven island perches, held signs and hardware exclusions.

Initial-source Search readiness passed **1,575 checks** (`search-readiness.json`), covering permanent Search fields, rapid typing, scope, Day/Week, navigation and reopen. This receipt predates the final moving-project-sign refinement; the local build still requires its own fresh exact-source Search gate. Runtime NSTableView reentrancy warnings were present and are retained in the log; the passing assertions are not a warning-free claim.

Final production source passed **12 individually attributed suites / 7,129 checks** across `combined-regressions.json` and `project-sign-native-view.json`. The combined invocation retained one fixture failure: the animation test assumed the board's layer was a direct child layer. The retry locates the actual owned native board view and verifies its geometry before testing an actual frozen animation midpoint. Production code did not change for that retry. The retry passed 126 recording-robot checks. The combined receipt itself remains marked failed; it is not relabeled as a whole-run pass.

The final-source robot suites passed 1,655 checks. Comments, native accessibility, navigation and workspace suites account for the other 5,474. `TaskExternalAccessibilityTests` ran its default **own-process native AX** mode; this is not a separate-client accessibility qualification. The earlier Explorer insertion failure did not reproduce: viewport width remained 383 points, and cards retained their positions both immediately and after the anchor guard expired. The old width-change failure and scrollbar-gutter sensitivity remain recorded; no Explorer production code or one-point tolerance changed.

The local build's mandatory fresh Search gate passed **1,575 checks** on the final source (`local-build-search-gate.json`). Total focused final-source checks including Search: **8,704**. All receipts reported no input changes during execution. `verification-summary.json` records production fingerprint, source snapshot and suite attribution. The compact saved-comment render was visually reviewed again.

## Local delivery

Built and installed **0.4.102 (158)** at `/Users/roeylibfeld/Applications/DaBin.app`. The installed app/updater executable and Info.plist hashes match the verified build; strict signatures passed. The installer preserved build 157 at `/Users/roeylibfeld/Applications/.DaBinBackups/20261108-192149-b2d7e4bc.app` and did not modify the archive. The installed app was relaunched as a new process (PID 29008). Exact evidence: `build-receipt.json`, `local-install.log` and `local-install-verification.json`.

Live Computer Use checks revealed the robot through its shortcut and activated its native accessibility button twice, including a workspace Close → reveal → reopen cycle. Both opens exposed the workspace header and focused permanent Search. These prove the installed activation path, not physical cross-application WindowServer routing at every island perch. Physical mouse/trackpad first-click qualification remains unverified.

The final standalone build retained an existing `WorkspaceZoom.swift:20` main-actor `needsLayout` warning. Native Search retained NSTableView reentrancy warnings. Neither is hidden by the passing focused assertions; this update is not described as warning-free. The existing build-157 timing, physical drag/media, viewport-gutter sensitivity and minimum-hardware qualification gaps remain separate and open. This is a focused bug-fix campaign, not a full-product or App Store qualification.

No Git commit/push, TestFlight upload or App Store change is included.
