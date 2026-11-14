# DaBin voice captions — qualification report

Candidate **0.4.105 (161)**, 9 November 2026. Implemented from the installed **0.4.104 (160)** baseline. Build 160 remains installed: the Mac is locked, so the required fresh native Search input gate and live interface qualification have not completed. No Git push, Apple upload/submission or public-page change was performed.

## Delivered behavior

- **+** opens New task, Voice recording and the existing Auto Capture by click or hover. Opening choices does not start recording.
- Voice setup defaults to **Mac audio + microphone**. Pause/resume and Stop & save retain a dated M4A caption in the chosen project; task attachments can start their own voice recording. Auto Capture remains clipboard/screenshot-folder monitoring, not screen video.
- English transcription runs locally after explicit model setup (approximately 486 MB). Anonymous speaker labels are available on macOS 15+. English transcription supports macOS 14; labels are voice clusters, not personal identification.
- Voice captions retain audio, date, transcript and speaker segments through task conversion, search, project changes, selection, export, backups, archive and Recently Deleted.
- The header uses an ear during audio recording and an eye for Auto Capture. DaBin holds a native tape-recorder prop. Reels are configured to stop on Pause, occlusion and Quiet/Reduce Motion.
- Failed/interrupted saves retain recoverable audio. Save retries deduplicate; project moves remain consistent during a save. Quit awaits recording saves and owned speech-worker cleanup.

## Passing evidence

| Scope | Result | Evidence |
| --- | --- | --- |
| Final Release production module | 185 sources compiled with warnings as errors | `final-regression-01.json` |
| Selected native regression suites | **32 passed** against verified current inputs, combined across two reports | `final-validation.json` |
| Voice-specific engine, store, coordinator and transcription lifecycle | **184 checks** within those suites | Canonical suite summaries |
| Python build/runner tests | **101 passed** | `python-final.log` |
| Store preflight unit tests | 33 passed | Script run recorded in this session |
| QA input and fixture tests | 9 + 29 passed | Script runs recorded in this session |
| Final unsigned Store Release | Compile and packaging preflight passed; exact source fingerprint verified | `store-build-final.json`, `store-preflight-final.log` |
| Actual offline speech and speaker separation | Two fictional voices retain returning-speaker identity; one voice stays one; silence invents no transcript | `speech/README.md` |
| Signed inherited speech helper | Real inference passed under OS network denial and under production-equivalent parent entitlements | `speech/inherited-sandbox-05/`, `speech/inherited-sandbox-06-production-entitlements/` |

The 32-suite result combines 31 passing suites in `final-regression-01.json` with the passing `lifecycle-final-01.json`. The latter corrected a **test fixture**: the install response incorrectly incremented its status-request counter. The assertion still requires exactly two real status requests. Production code did not change between these runs. The aggregation verifies each suite's current source, resources, test and runner hashes; the initial failed report remains intact.

The final checks cover archive recovery, backup/restore, transactional batching, removal, lifecycle, previews, clipboard retention, task conversion, local/scoped/bounded search, weekly dates, Auto Capture/robot presenters, project/card management and navigation. They are selected regression coverage, not the entire registered GUI/performance suite.

## Corrections made during qualification

- Exact fractional meeting timestamps survive recovery; repeated recovery does not duplicate a caption.
- Interrupted saves, subscriber/explicit-save races, sequential recovery and project remapping preserve destination and original audio.
- Empty setup cleanup cannot remove newly written audio. Temporary recording files are removed only after durable import.
- Old `.transcribing` metadata recovers on startup. Normal Quit cancels and awaits the exact helper, including resistant processes, without terminating unrelated processes.
- Overlapping model-status checks are coalesced; model jobs wait for the status request; stale responses cannot overwrite completed setup.
- Voice cards skip generic Quick Look work and stale generic thumbnails. Their accessible preview remains exposed when transcript text is present.
- Download progress/Cancel remain visible in voice details, and initial transcript-save errors are shown.
- Nested helper resource bundles are staged/signed before the helper and outer app. Source permission/privacy text now distinguishes optional voice recording from ordinary capture.

## Resource and packaging scope

Cards do not decode audio. Playback creates AVPlayer only on Play and removes progress observation when paused/hidden. The elapsed recording clock is observed by its small readout; models live in a separate worker that exits after a job. Recording is bounded to one hour or 1 GiB of raw PCM, with additional mixing space required.

The fictional two-speaker cold inference measured 22.63 seconds and 502.1 MiB peak sampled **helper** RSS; warm one-speaker and silence runs used less. These are not total app/ANE memory, battery or minimum-Mac measurements. See the speech report for exact method and limitations.

An earlier parallel compile hit a 300-second compiler deadline; it did not execute the requested app tests. The final sequential module compiled in 357.579 seconds using a separate 900-second compilation allowance. Runtime and app-performance gates were unchanged. The runner now terminates its exact spawned process group on timeout instead of leaving compiler children behind.

Final unsigned Store packaging validation passed and is recorded separately in `store-build-final.json`. An initial raw Xcode build passed compilation but lacked the standard candidate builder's source fingerprint and had a stale generated project inventory. Regenerating the project and using `build_store_candidate.py` produced the verified final artifact. Its only Xcode warning is skipped AppIntents metadata extraction because DaBin has no AppIntents dependency. An unsigned compile is not a signed distributable or proof of Apple acceptance.

## Remaining qualification

The Mac still reports a locked desktop. Native robot animation, real playback progression, 400pt menu/detail interactions, keyboard/search input and local installation remain pending. Existing failures caused by occlusion/locked playback are retained; a static render is not presented as an animation pass.

Actual permission prompts, live microphone/system-audio routing, protected audio, sleep/device/display interruptions, long/noisy meetings, macOS 14 hardware execution and minimum-supported-Mac battery/resource budgets also remain pending. The inherited workspace timing gate and prior hardware/distribution limits are not waived.

Use [LIVE_ACCEPTANCE.md](LIVE_ACCEPTANCE.md) for the remaining checks, and [IMPLEMENTATION.md](IMPLEMENTATION.md) for ownership and recovery behavior. Voice records introduce schema 12; older readers must not rewrite an archive containing them. Model files and unfinished sessions are excluded from ordinary archive backups.

Actual app artwork: [robot holding the recorder](../voice-2026-11-09/static-native-renders/voice-robot-static-native-illustration@6x.png). This is a still native render made with Reduce Motion, not a verified moving reel capture.
