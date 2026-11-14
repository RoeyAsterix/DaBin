# Local audio recording option — 10 November 2026

The installed app was 0.4.104 (160), before the voice recording feature. The current source contains the option in both distribution configurations; permissions and transcription models do not hide it.

Built and installed local Release **0.4.105 (161)** from production fingerprint `3852e5cacfcbb1591ba607f77d99452470887a1ca76607d1e7c0301deb4c90d5`, then reopened it. The direct build's required SearchInputTests passed all **1,585 checks**. The build and installer verified local ad-hoc signatures; installed application, voice helper and updater executable hashes match the build receipt. The new app remained running after launch.

The old app quit normally and is preserved at `/Users/roeylibfeld/Applications/.DaBinBackups/20261110-214144-f21caed3.app`. The installer replaced the app bundle without modifying the user's archive.

## Access

- Header **+ → Voice recording → Start recording**. The panel is titled **Voice caption**.
- Inside a task: **Attachments → microphone button**.
- Mac audio is recorded, with an optional microphone. macOS permission requests occur when recording starts.
- English transcription requires its optional local model download; audio recording does not.

No recording was started and no model download or Apple upload was performed. This local installation does not close the previous performance, live-input/audio or signed-distribution gates. Live interaction with the installed menu was not automated; menu wiring and visibility were verified in source, with the previous native interaction results retained separately.

Evidence: [installed verification](installed-verification.json), [build receipt](local-build-receipt.json), [search test report](search-input-report.json), [installer log](install.log).
