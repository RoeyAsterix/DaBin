# Voice captions: remaining native acceptance

Candidate: 0.4.105 (161). These checks are **pending**, not inferred from synthetic PCM or helper tests. Use an unlocked Mac and a fictional meeting; the automated test campaign did not open recording hardware.

1. At 400pt workspace width, open **+** by click and hover. Verify New task, Voice recording and Auto Capture remain reachable. Opening the menu or setup must not request recording permissions.
2. In voice setup, verify Mac audio plus microphone is the default. Start only after choosing a fictional audio source. Check the actual macOS permission allow/deny/retry paths and confirm system audio and the selected microphone are both audible in the saved recording.
3. Verify the fixed header shows the ear, the robot holds its recorder, and reels run while recording. Pause must freeze the elapsed time and reels. Resume must omit paused time from the saved audio. Quiet/Reduce Motion and hidden windows must stop reel motion.
4. Hide/reopen the workspace and controls during recording. Stop & save, play, pause, seek, reach the end, replay, and leave the detail. Leaving playback must stop its observations. Verify the recording's start date/time, selected project and immutable original.
5. Convert the voice caption into a task. Verify its audio, transcript, selection, comments and planning remain available. Search a phrase in Projects, Tasks and Captions; archive/restore and export the record. Ordinary Auto Capture must still use the eye and its original settings.
6. Run explicit English model setup. Cancel and retry setup, then transcribe a fictional meeting offline. Verify progress/Cancel remain visible in both setup and detail, errors are visible, and the helper exits. macOS 15+ must show anonymous speaker labels; macOS 14 must clearly offer transcription without speaker separation.
7. Record a fictional session across sleep/wake, microphone disconnection and display removal. Audio must finalize or remain recoverable, with a visible interruption reason; recording must never resume automatically. Relaunch and recover without reopening audio devices.
8. Quit during recording, saving, model setup and transcription. Verify durable save or an explicit keep-open error, bounded helper shutdown and no orphan process. Use an isolated archive for storage-failure scenarios.

Run the canonical native suites sequentially after unlock: `SearchInputTests`, `VoiceUIInteractionTests`, `VoiceRecordingRobotTests`, `VoiceCaptionPlaybackTests`, `HeaderInteractionTests`, `WorkspaceWindowTests`, `TodayTaskCardTests`, `TaskCommentsPresentationTests`, and `CaptionSelectionInteractionTests`. The normal local builder must run its fresh Search input gate before installation; this is not bypassed by the headless checks.

Also pending: minimum-supported-Mac/OS testing, long real meetings, noisy/overlapping speakers, total app plus Core ML memory, battery cost, and exact signed Apple-package qualification. The one-hour/1 GiB session limits are safeguards, not proof of a one-hour hardware stress pass.
