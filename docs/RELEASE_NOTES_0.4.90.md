# DaBin 0.4.90 (146)

- Double-click the visible robot head to tuck the open workspace back to the configured companion location, whether the camera island or selected corner.
- Uses the existing return animation while preserving your current view, unfinished edits and recording state. Ordinary dragging and the other expand/restore controls remain available.

The [current QA report](qa/head-double-click-2026-11-02/REPORT.txt) records eight passing selected native suites, a separate fresh 923-check Search input pass, and verified local build, installation and process launch. These are selected direct-channel results with local ad-hoc signing, not a fresh full-app or Apple-signed Store qualification. Earlier [recording-sign verification](qa/recording-sign-2026-11-01/REPORT.txt) and [build 144 optimization results](qa/optimization-2026-11-01/REPORT.txt) retain their original scope and unresolved gates. This interaction change does not establish production or App Store readiness.

Build 146 is now available in the **Personal Testing** internal TestFlight group for Apple silicon Macs running macOS 14 or later. The [internal testing handoff](qa/internal-testing-2026-11-02/READINESS.txt) records the validated uploaded package, fresh full Store QA (145/148, followed by two passing test-fixture corrections), installation guidance and remaining acceptance work. Large-archive workspace zoom still exceeds its timing budget. The public App Store release remains unsubmitted.
