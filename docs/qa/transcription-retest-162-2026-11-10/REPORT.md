# Local English transcription retest — DaBin 0.4.106 (162), 10 November 2026

All four offline engine cases passed using a byte-for-byte copy of the installed helper and copies of the models in the installed app’s own VoiceModels directory. The helper, production service and protocol were checked against [the build receipt](installed-match.json). All 42 pinned model payloads (486,012,664 bytes) matched their expected hashes. The isolated parent macOS sandbox had no network entitlement and demonstrated OS network denial; the helper inherited that sandbox. No microphone, personal recording, or production capture archive was used.

| Fictional AAC/M4A input | Duration | Observed transcript and speakers |
| --- | ---: | --- |
| One speaker | 22.88 s | All 63 reference words; one anonymous speaker. |
| Two speakers, first voice returns | 35.39 s | All 93 words; Speaker 1 → Speaker 2 → Speaker 1. |
| Fresh design-review memo, speaker labels off | 5.34 s | All 15 words; no speaker label requested or assigned. |
| Silence | 12.00 s | No words, segments or speakers. |

The three speech clips had zero word edits across 171 reference words after ignoring case and punctuation. The one- and two-speaker regressions share some scripted speech. The fresh memo illustrates the scoring limit: the engine inserted a comma after “Thursday” where the reference had a period. All output segment times were ordered and within the audio; input bytes stayed unchanged and the production service cleaned up its conversion directories.

[Scores, reference texts and actual transcripts](run-20261110T213939Z/results.json) · [Production service results and timestamps](run-20261110T213939Z/engine.json).

The caption flow also passed. A separate sandbox host used the build-162 helper, DaBin’s production voice controller and a complete QA copy of the models to transcribe a fictional voice caption. A second process reopened the archive: the text, speaker labels, segment times and original audio matched. Global search found “blue bicycle”; project search found “contact form” only in the expected project. The reopened detail displayed the recognized text and timestamps. [App-flow run](app-flow/attempt-002/result.json) · [Reopen and search checks](app-flow/attempt-002/reopen.json) · [Rendered voice caption](app-flow/attempt-002/reopened-detail.png).

An [initial test copy](run-20261110T213835Z/engine.json) deliberately staged only the manifest payloads and DaBin receipts; model availability reported ready but offline loading failed. The installed folders also contain the SDK’s revision stamps and metadata. Including those in the isolated copy fixed the test without changing the installed app or models. Readiness alone is therefore not proof that a partially copied cache can transcribe. The successful run used real inference, not a mocked result or a readiness flag.

These are controlled, clean synthesized English voices; they do not measure accuracy with background noise, overlapping speakers, accents, or live audio capture.

To repeat the installed-model check on this Mac, run `python3 docs/qa/transcription-retest-162-2026-11-10/run_retest.py` from the source checkout. The runner expects local build 162, both installed model packages, the fictional `native/build/voice-qa/fixtures` inputs, the Samantha system voice, and the Xcode command-line tools. It writes a new timestamped evidence directory alongside this report and exits with a failure if a scoring or integrity check fails.
