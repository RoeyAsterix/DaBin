# DaBin 0.4.105 (161) — voice captions and task attachments

Local feature candidate; release acceptance remains false and installed build 160 is unchanged. The [current QA report](qa/remaining-issues-2026-11-10/REPORT.md) records Header/Search/playback/robot passes, failed zoom/VoiceUI hover gates and uncompleted live task-drop/audio qualification. [Archive04](qa/remaining-issues-2026-11-10/distribution/README.md) is prepared and unsigned; no new Apple upload or submission occurred.

- Open **+** by click or hover for New task, Voice recording and existing Auto Capture.
- Record Mac audio with an optional microphone, enabled by default. Pause/resume and Stop & save preserve a dated voice caption in its chosen project. Tasks can receive a voice attachment directly.
- Add optional English transcription that runs locally after a one-time model download. On macOS 15+, anonymous speaker labels distinguish voices within a recording. A voice caption can become a task without losing its audio or transcript.
- Audio cards show duration and transcript excerpts. Details provide playback, seek, Copy text and retry; transcript text uses DaBin's existing Search. Archive, export, backups and Recently Deleted retain the recording.
- While voice recording is active, the header shows an ear and the same robot holds a tape recorder. Its reels stop on Pause, while hidden, and with Quiet/Reduce Motion. Regular Auto Capture uses the eye and retains its project sign.
- Interrupted recordings have a recoverable local session. Save retries are idempotent; ongoing recordings follow project rename/move changes. Quit gives recording saves and local speech-helper cleanup a bounded wait; timeout preserves recovery and cancels quitting.
- Drag files, images and saved captions onto task cards or into an open task to attach them. Existing captions retain their identity, original date and content; dropping them again onto the same task does not duplicate them. External files are copied into DaBin with their originals preserved.
- Shared attachment feedback and destination checks cover Tasks, Captions/Week, Projects grid/Explorer and search. Title/comment editing remains available; stale or deleted destinations cannot receive delayed files.

English transcription supports Apple Silicon/macOS 14+. Speaker separation requires macOS 15+. Model setup downloads approximately 486 MB; audio and transcript content stay on the Mac. Protected system audio may be unavailable. Sessions stop at one hour or 1 GiB of raw audio and require additional space for the mixed original. Headphones reduce microphone echo. Speaker labels and transcription can be inaccurate.

Voice records introduce schema 12. Older versions cannot safely open an archive containing voice captions; create a current-format backup before changing versions. Downloaded models and unfinished sessions are excluded from ordinary archive backups.

[Implementation and test boundaries](qa/voice-captions-2026-11-09/IMPLEMENTATION.md) · [Offline speech and signed-helper evidence](qa/voice-captions-2026-11-09/speech/README.md)

[Historical task-attachment qualification](qa/task-attachments-2026-11-09/REPORT.md): 11 selected native suites and 101 Python tests passed on that recorded source. The Mac was subsequently unlocked and current native Search passed, but CUA inspection timeouts prevented accepted live task-drop/hover observations; installation remains pending.

[Earlier TestFlight preparation campaign](qa/testflight-readiness-161-2026-11-09/REPORT.md) records the Projects/Week correction and retained export failure. The [10 November campaign](qa/remaining-issues-2026-11-10/REPORT.md) owns current-source qualification and archive04 status. Earlier counts retain their original source scope.
