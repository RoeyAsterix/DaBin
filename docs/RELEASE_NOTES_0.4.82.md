# DaBin 0.4.82 (138)

Adds **Settings → Access → Workspace zoom**. Turn it off to lock the current workspace scale. Pinch, Command-scroll, workspace zoom shortcuts and the View menu stop changing that scale. Re-enable it to adjust the scale again. The choice persists after restart.

Turning zoom off ends an active workspace gesture and discards its queued frame, preserving the last visible scale. Scrolling, Back/Forward, macOS accessibility zoom and image/PDF/document preview zoom retain their existing behavior. The separate **Resize window with zoom** preference still controls window resizing for previews.

This local change does not resolve the performance, stability, hardware, signing or external submission gates in the [build 137 QA report](qa/app-store-readiness-2026-10-16/REPORT.txt). The existing [App Store materials](app-store/submission-pack-0.4.81-137-2026-10-16/README.txt) are frozen to 137 and need source/version verification before use with a later candidate. DaBin remains free, with no ads or in-app purchases.

[Feature verification](qa/workspace-zoom-setting-2026-10-16/REPORT.txt): four native suites (1,931 assertions), fresh Search (887 checks), local build/install signatures and ten live Settings/restart checks passed. Local version 0.4.82 (138) is installed; the original zoom-enabled preference was restored after testing.
