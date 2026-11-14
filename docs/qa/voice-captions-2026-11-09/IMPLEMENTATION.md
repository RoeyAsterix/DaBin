# Voice captions — implementation and qualification

Date: 9 November 2026. Feature candidate: 0.4.105 (161), based on the installed 0.4.104 (160) source snapshot recorded in baseline.json. Work in progress: this document does not establish an installed build or Apple distribution.

## User-visible flows

1. Click or hover over **+**, then choose **Voice recording**. New task remains available. The eye option retains existing clipboard/screenshot-folder Auto Capture; it is not screen-video recording.
2. Choose an optional meeting title. Mac audio is included; the microphone defaults on and can be disabled before starting. The selected project/task is retained throughout the session. Press **Start recording** to request macOS permissions and begin.
3. The fixed header slot shows an ear. The same DaBin robot holds a small tape recorder with compositor-driven reels at its chosen island/corner location. Paused recording keeps the recorder visible without moving reels. Quiet/Reduce Motion keeps status visible and still.
4. Pause/resume, or **Stop & save**. Closing the controls only hides the panel. Saving retains an M4A original and the meeting's original start date/time, even if a recording finishes after midnight. Open the saved caption or make it a task; task attachments can start their own voice capture.
5. Optional English speech-model setup downloads approximately 486 MB once. Transcription then works offline. Generic Speaker 1/2 labels identify voice clusters within a recording, not a person's real identity. Speaker separation requires macOS 15+; English transcription supports macOS 14. Speech models can make mistakes, especially with overlaps and poor audio.
6. Voice cards have an audio preview, duration and transcript excerpt. Details offer local playback, seek, transcript, Copy text and retry. Transcript text participates in existing Search. Existing project, task, selection, export, archive, delete and restore flows retain the audio and metadata.

## Ownership and data lifecycle

- **VoiceAudioRecorder.swift** owns ScreenCaptureKit audio, AVAudioEngine microphone capture, separate aligned PCM tracks, pauses, limits, interruption handling, a bounded writer and streamed mixing. It never registers or persists a screen-video output. Mac audio excludes DaBin's own playback.
- **VoicePendingArchive.swift** writes a private UUID destination receipt before devices open. Failed/interrupted saves retain their CAF tracks and manifest under VoicePending; recovery is offered when opening the recording controls. Recovery never turns on hardware. Temporary sessions are deleted only after journalled archive import commits.
- **VoiceRecordingCoordinator.swift** freezes destination context, imports the mixed M4A once, handles recovery and initiates optional transcription only when installed models are ready. The source remains preserved when transcription fails.
- **VoiceCaptionMetadata.swift**, **Domain.swift**, **CaptureRepository.swift**, **OriginalFileStorage.swift**, **CaptureStore.swift** add validated voice metadata to an ordinary retained file capture. Voice records use schema 12; ordinary captures remain schema 11. The import journal carries voice identity/title from the first commit. Recording receipts prevent duplicate recovery imports.
- **VoiceQuitCoordinator.swift** bounds the complete stop/save/shutdown wait and cancels quitting on timeout while preserving recovery. **VoiceTranscriptionController.swift** owns one model job and updates only the touched voice record, including search text. **VoiceTranscriptionService.swift** runs a separate bounded JSON helper, with cancellation tied to the exact child process. The helper exits after each operation to release models.
- **VoiceTools/** pins FluidAudio 0.17.7 and public Core ML model revisions/checksums. The explicit install command permits model downloads; inference disables them. Models are not bundled in the app or ordinary backups. Licenses/attributions ship with the helper.
- **RecordingHeaderControls.swift**, **VoiceRecordingPanel.swift**, **VoiceCaptionDetailView.swift** own UI composition. **VoiceCaptionPreview.swift** keeps cards decode-free and allocates AVPlayer only on Play. Hidden/paused playback removes progress observation.
- The existing robot/AppKit input surfaces remain intact. **VoiceRecordingRobotView.swift** supplies the held recorder; robot hosts prioritize it during voice recording and restore the normal project sign afterward.

## Limits and compatibility

The shipped recording configuration stops at 1 hour or 1 GiB of raw PCM; the smaller limit wins. Mixing needs additional disk space. Protected audio may not be capturable. Use headphones to reduce microphone echo. macOS permission denial is surfaced; recording never resumes automatically after sleep or launch.

Once voice captions exist, older builds that only understand schema 11 must not open and rewrite this archive. Make a current-format backup before changing versions. A full manual data-folder copy must be made while DaBin is quit; ordinary backups exclude unfinished sessions and downloaded models.

## Evidence and remaining qualification

[Historical feature qualification](REPORT.md): 32 selected native suites and 101 Python tests passed on that recorded source. The [10 November follow-up](../remaining-issues-2026-11-10/REPORT.md) now owns current source `3852e5ca…`: Header 5,168, SearchWindow 202, SearchInput 1,585, silent-file Playback 28 and Robot 38 checks pass in separate runs. VoiceUI completes 29 checks then fails its synthetic-hover assertion; canonical acceptance remains false. A short live fixture advances 37 MainActor heartbeats and exits normally, but CUA timeouts leave actual task-drop/hover acceptance incomplete. Current tooling passes 185 tests and Archive04 passes 57 unsigned packaging checks. Live hardware, minimum-OS, signed installation and Apple export remain unqualified; installed build 160 is unchanged.

Keep baseline, initial failures and final-source results separate. Synthetic PCM and fictional speech tests establish algorithm/storage behavior, not live device or minimum-hardware qualification. Real permission prompts, microphone routing, protected audio, sleep/device disconnection and macOS 14 hardware require explicit acceptance checks. Existing build-159 workspace timing and other previously recorded hardware/distribution limitations are not waived by this feature.
