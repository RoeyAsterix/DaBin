# Bubble workspace QA, November 14, 2026

DaBin’s local Bubble workspace passed 167 registered native suites across several direct Release builds on Apple Silicon running macOS 27.0.1. The campaign covered 66 suites that require a window and 101 other suites. It used fictional records in isolated archives and included Classic compatibility checks. The ledger identifies the source fingerprint and test hash for each suite’s final passing result. The campaign also passed 115 Python tests. [Native suite ledger](native-suite-results.json)

The final search run passed 1,585 checks covering typing, paste, editing, result matching and navigation across Projects, Tasks, Captions, Day and Week. All 231 inputs recorded for that run, including all 218 production Swift files, matched the working sources when this report was prepared. The 167-suite total includes earlier revisions. The final search run used the direct Release configuration and is separate from the earlier TestFlight build 180 qualification. [Build 180 qualification](../testflight-180-final/README.md)

The UI fixtures exercise creating and editing captions and tasks, attaching and exporting files, opening menus, working with reminders and returning to saved drafts. The screenshots use the fictional Juniper Coffee project. [Captions](captions.png) · [Task detail](task.png) · [Capture menu](new-capture-menu.png) · [Menu and card transitions](transitions.gif)

On two connected displays, the installed Bubble window followed a title drag to the second display and back at its original 400 × 949 point size. A separate Release fixture passed 565 movement and resizing checks at 200% workspace zoom. A populated workspace passed 11,795 checks across 24 moves between 1× and 2× displays, including preservation of drafts and selections. [Installed-window drag trace](cross-display-drag.txt)

A 30-second zoom test started with 5,000 records and recorded 114 arrivals during five zoom cycles. The 95th-percentile input-to-layout time was 28.52 ms against a 50 ms budget. The steady zoom run-loop interval was 32.66 ms at the 95th percentile against a 33 ms budget. One interval reached 202.84 ms during a burst of 100 arrivals. A ten-minute soak remains unmeasured.

Voice, notifications and reMarkable used controlled fixtures. Physical microphone input, tablet hardware, live cloud sync and a physical two-finger pinch remain unverified by this campaign.
