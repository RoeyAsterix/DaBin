# DaBin privacy & your data

Updated 11 December 2026

## Your daily board stays on your Mac

DaBin saves the content you choose to paste, drop or type: text, links, files, tasks, comments and reminders. If you separately enable Auto Capture, it can also save later clipboard changes and new image files from a folder you authorize as your screenshot location. DaBin keeps capture time, any available source path or URL, best-effort source-application information for automatic captures, and local preview information. These help you find your work again. Original files stay at their source; DaBin keeps its own copies.

DaBin has no account, cloud sync, ads or developer analytics. The developer does not receive your captures or searches. Text recognition and transcription run on your Mac. DaBin does not track you across apps or websites.

## Optional Apple Intelligence assistance

When you choose Catch me up, Find actions or Draft with Apple Intelligence, DaBin passes short excerpts of the relevant saved items to Apple’s on-device language model. The model runs on this Mac. DaBin keeps source links with the result so you can review the saved work. You choose which tasks to add, which files to include in a handoff and whether to use the suggested brief. Apple Intelligence is optional in Settings → AI Tools → Use Apple Intelligence. It is off when no preference has been saved; an existing explicit on/off choice is preserved. Turning it off blocks new model requests, cancels active generation and rejects late results even if you enable it again. Voice recording and transcription, ordinary local search, saved transcripts and earlier saved recaps remain available. This option does not enable Private Cloud Compute or another external AI provider.

## Meeting context on this Mac

Meeting assistant can use the selected named project's saved notes, earlier transcripts and saved items as background. New recordings offer this choice in Recording options; existing meetings retain transcript-only scope until you enable project context. An optional agenda, names and terminology brief is saved with the recording. Review project context works before and during recording; during recording it searches using your brief and latest comments without starting generative inference.

Retrieval reads DaBin's existing local archive, never scans other folders, follows links or contacts a service. Unfiled meetings do not search across projects. Deleted, archived, unrelated-project and later-dated captures are excluded. Saved transcript corrections take precedence over the original transcript. Generated recaps are not fed back as historical transcript evidence.

A bounded request-scoped text index uses keyword matching and installed Apple sentence embeddings where available. Context vectors remain in memory for that request; no separate persistent vector database or downloaded embedding model is created. A short selection of historical excerpts goes only to Apple's on-device system model with the current transcript. Background records are not evidence of a new assignment or decision. No hosted inference, cloud transcription, upload or cloud fallback is used. Missing local models produce an error; explicit generic model setup remains separate from processing meeting content.

The exact background excerpts, source identifiers and revision hashes supplied to a recap are saved with it so you can inspect them. These excerpts remain part of that recap even if an original source is later edited or deleted; changed or unavailable sources are labeled. Refreshing the draft replaces its background excerpts. Turning off project context and refreshing produces a transcript-only draft. Local meeting metadata and context excerpts share the archive's normal backup, export and deletion behavior and are not separately encrypted by DaBin.

## Local text recognition and search

Search recognizes a small set of local type/date phrases and shows them as removable filters. Quoted phrases stay literal; spelling suggestions apply only when you choose them. Matching text is highlighted using your Appearance preference. Neither queries nor these preferences are sent to a search provider.

Optional image-content search uses a separately downloaded TinyCLIP model. Choosing Download & enable contacts GitHub for about 169 MB of model files; that host receives your IP address and ordinary download information. DaBin verifies fixed file sizes and checksums before compiling the models on this Mac. Saved images and query text are not uploaded. There is no cloud fallback and no video analysis.

Image search creates a private, rebuildable vector cache under this Mac's user cache folder. This is separate from the temporary encrypted text-index cache described below; image vectors persist between launches and are not encrypted by DaBin. They contain image-derived numeric representations, not a copy of the original image or a history of query text. Deleted captures are excluded immediately and their cached vectors are pruned as the library refreshes. Search image contents can be disabled, or its model and vector cache removed, from Search. Image indexing runs while Search is open, one saved image at a time, and pauses in Low Power Mode or under serious thermal pressure. Similarity results can be inaccurate.

DaBin uses Apple frameworks on this Mac to recognize text in saved images, screenshots, PDFs and supported text documents. It reads DaBin's own saved copy after the capture succeeds. Recognition does not record the live screen, contact a website, use an external AI service or upload the file or recognized text. It does not require Screen Recording permission.

Recognized text is stored with the capture in the same local archive and is used by Search and text exports. A PDF with an existing text layer is read directly; image-only pages are recognized locally. DaBin limits the amount of very large documents it processes and reports a partial index when that limit applies. You can inspect recognized text in capture details and rebuild the local index from Settings. Moving a capture to Recently Deleted hides its recognized text from search; permanently deleting the capture also removes its recognized text.

Search may also use a bounded, encrypted temporary index cache on this Mac. DaBin removes these cache files during a normal quit and keeps their encryption key only in memory. This cache does not encrypt your saved archive.

## Manual capture

With Auto Capture off, DaBin reads the clipboard when you explicitly paste or use a shortcut to save copied content. Hovering over the robot does not read it. DaBin reads your pointer position to reveal the robot at a screen corner or, if you select it on a compatible Mac, around the built-in camera island. Camera-island placement uses ordinary macOS screen safe-area geometry; it does not use the camera, record your screen or monitor what you type elsewhere.

Manual file captures are accessed through your paste, drop or Import files selection. DaBin monitors the folders you separately authorize for Auto Capture screenshots, reMarkable notebook import, or Codex history. For Codex, your saved project, chat, date, and file-type selections control which deliverables are imported. Theme, window position, robot-home, preview and Auto Capture preferences are stored locally. Optional global shortcuts register only the combinations you choose in Settings or Manage Projects. Project shortcuts are off by default. A project shortcut can file a selected DaBin card or save copied content directly to its project. Shortcuts do not monitor general typing or require Accessibility permission.

## Optional Auto Capture

Auto Capture is **off by default**. Clipboard and screenshot-folder monitoring have independent switches. Clipboard capture does not require a screenshot-folder grant. Existing installations that enabled the previous combined Auto Capture setting retain both channels during migration. When clipboard monitoring starts, DaBin records the clipboard's current change count as a baseline. It does not import what was already on the clipboard; only changes made after enabling or resuming monitoring are considered. Choosing Pause stops both channels; disabling an individual switch stops that channel. Content already saved remains in your archive until you permanently delete it.

To watch screenshots, DaBin asks you to choose their save folder with the macOS folder picker. It stores a security-scoped bookmark locally so it can regain access to that chosen location while monitoring is enabled. Existing images form a baseline and are not imported when monitoring starts. New regular image files added there are treated as screenshot captures, even if another app created them for a different purpose, so DaBin recommends a dedicated screenshot folder. DaBin does not scan unrelated folders. Revoking the folder grant stops screenshot-folder capture until you choose a folder again; independently enabled clipboard capture can continue.

macOS does not provide apps with a public notification for every system screenshot. Folder monitoring therefore covers screenshots written to the location you chose. A screenshot whose destination is the clipboard can be detected as a later clipboard change. Screenshots saved elsewhere are outside the chosen folder monitor. DaBin reads the resulting file or clipboard representation; it does not record the live screen and does not request Screen Recording access for this feature.

DaBin saves a source application when macOS makes one reasonably identifiable at capture time. This is best-effort information: focus can change, and the app can be unknown or imprecise. It is not proof of where content originated. DaBin itself and common password managers are excluded by default. Because source detection has limits, these exclusions are an additional safeguard rather than a guarantee. Pause or turn off Auto Capture before handling content you do not want it to observe.

Clipboard actions marked by their source as concealed, transient or automatically generated are skipped before DaBin reads their content. These markers are voluntary; unmarked sensitive content can still be captured. Adding a source-app exclusion also cancels that source's pending automatic saves before they commit. Explicit manual Paste remains your choice.

For a single image seen through both the screenshot folder and clipboard within a short interval, DaBin compares a normalized image fingerprint and suppresses the second channel's copy. Copying the same image again through one channel remains a new action. Automatic captures use the same local archive as manual captures. Their contents are not uploaded. Automatically captured links never fetch website previews, even if Fetch link previews is enabled for manually saved links.

Successful automatic saves produce a brief robot confirmation after the item has been saved. The confirmation uses the item type or a combined "Saved N items" acknowledgement rather than the saved text, image or file. Clicking the revealed robot opens DaBin, including while it moves. Quiet mode and Reduce Motion keep these confirmations still.

When Auto Capture is actively monitoring a named project, the persistent robot holds a sign with that project name. Pausing removes the recording sign and stops automatic capture; the robot remains available for manual actions. These local labels can reveal a project name to someone viewing your screen. The menu bar uses a red recording symbol while capture is active, including when the board is closed or Quiet mode is on. The robot panels request exclusion from window capture, but macOS does not guarantee that every screenshot or third-party screen recorder will honor that exclusion.

Four or more successful automatic actions in the same capture hour appear as an expandable hourly group in Captions' Day view.

## Optional voice captions

Choose **+ → Meeting assistant → Start recording** to record Mac audio, your microphone or both. In Recording options, **Test audio** checks the selected inputs for three seconds and discards the temporary clip without archiving or transcribing it. macOS asks for the relevant permissions. On macOS 14.2 and later, DaBin can request system audio alone with Core Audio. It uses ScreenCaptureKit with Screen Recording permission on earlier systems or when screen access is already available. DaBin does not register a video output, save screen frames or make a screen video. Some protected audio is unavailable. DaBin excludes its own playback from system audio capture. Use headphones to reduce microphone echo and tell participants before recording.

The header shows a red ear while audio recording is active, and the island/corner robot holds a recorder. Pause stops audio capture and the reels. Stop & save retains a local M4A original with the meeting's start date, time and selected project. Sessions stop at one hour or 1 GiB of raw audio. Sleep, a device interruption or a limit can finish and save a partial recording. Temporary raw tracks and a destination receipt remain in the local VoicePending folder until the archived caption commits; interrupted recordings are recoverable from the recording panel. They are removed after successful import. No recording resumes automatically after sleep or launch.

Optional English transcription and anonymous speaker separation run on this Mac using locally installed models. After setup, transcription works offline. DaBin has no cloud transcription fallback: if required local models are missing or local processing fails, it reports the problem rather than sending the recording to a service. Audio, transcript content and speaker labels are not sent for transcription. English transcription supports macOS 14 or later. Speaker separation requires macOS 15 or later. Speaker labels distinguish voices and may be wrong when voices overlap or audio is unclear.

Speech models are optional and download only when you explicitly choose model setup. Opening DaBin or its voice controls, recording a voice caption, or checking model availability does not start a model download. You can record and play back voice captions without downloading the models.

If you choose model setup, DaBin downloads the model files from Hugging Face without signing you in: about 464 MB for English speech, plus about 22 MB for speaker separation on macOS 15 or later (about 486 MB for both). The host receives your IP address and the files requested. It may log the download time, approximate location and a hashed IP address. DaBin does not send your recordings, transcripts or speaker labels to the model host. For details about the host's use and retention of download information, see its privacy policy at https://huggingface.co/privacy. These download requests are separate from transcription, which runs on your Mac.

Models are kept in VoiceModels inside the DaBin data folder; helper scratch audio is removed after each job. Saved recordings, transcripts and anonymous speaker segments are part of the same local archive, task conversion, search, exports, Recently Deleted and backups as other captions. Model downloads and unfinished recording sessions are not included in ordinary archive backups. Local recordings and transcripts are not separately encrypted by DaBin. Stop recording and quit before manually copying or removing the complete data folder. Model and SDK credits are available from the voice-recording controls.

## Optional AI work import

Opening Settings → AI Tools checks for supported installed apps and the expected Codex sessions folder. Discovery uses local app and folder metadata. When local assistance is enabled and available, DaBin can also ask Apple Intelligence to identify additional AI apps using public app metadata, such as app names, from the Applications folders on this Mac. The on-device model can suggest a setup action using the detected tools. Paths, chats and file contents stay out of these model requests. Discovery does not create a connection.

Choose **Connect Codex** in Settings → AI Tools. macOS asks you to select your local Codex sessions folder and DaBin keeps a read-only bookmark. DaBin reads local workspace paths, conversation identifiers and titles or a short opening prompt to build the project and chat picker. Choose a workspace, all its chats or individual chats, a date scope, and a destination in DaBin. Each connected project has its own chat selection and destination.

DaBin saves completed user prompts, available final replies, conversation and turn identifiers, dates, reported file changes, explicit output references, and historical file contents when present in the record. It saves the names of MCP servers associated with an exchange. Internal model reasoning, tool arguments and tool results are excluded. You can search the saved exchanges offline. Opening the original chat reads visible user and assistant messages, including progress updates, from the connected local history within your selection. A current file revealed in Finder can differ from the saved version. Codex operates under its own account and data settings.

DaBin watches for changes while open and catches up when it reopens. **All chats** includes future chats in that workspace. **Pause capture** defers imports until you resume. You can stop syncing individual projects or disconnect Codex and remove its history bookmark. Previously saved captures remain in your archive. Older activity-export connections can switch to automatic capture.

**Import Claude chats** reads a data export you select on your Mac. You choose which conversations to save. DaBin stores their visible prompts, replies, dates, conversation identifiers and any MCP server names identified by tool calls in the export. It copies files you explicitly attach to an exchange.

DaBin checks a few named export locations and can look for recognizable export folders inside a folder you choose. Discovery uses folder and file names. Choose a result to grant read-only access to that export folder. You can preview and import files once, or choose a project and enable watching. A watch saves new and changed supported files from the top level of the connected folder, including changes it finds when DaBin reopens. Disconnect removes the grant. Saved copies stay in your archive until you remove them.

In AI Tools you can also review MCP servers declared by supported apps. A configured server and a server recorded in a project’s imported work are labeled separately. DaBin reads the configuration you authorize locally. Server commands and credentials stay out of Apple Intelligence requests.

For supported public HTTPS servers, choosing to list tools sends a technical request to the displayed server. That server receives your IP address and the MCP protocol messages needed to return its tool catalog. DaBin sends no project contents or saved account credentials and does not invoke any listed tool. Other connections can be managed in the original AI app.

**Save Figma Make work** stores the editor link, text, date, optional file and any MCP server names you supply. Opening the editor link takes you to Figma. Importing either source takes place locally without signing in to Claude or Figma through DaBin. Items you select for a project ZIP include their saved conversation text, MCP server names when present, and attachments.

## Optional reMarkable notebook import

Connecting reMarkable is optional and starts disconnected. In Settings → Storage, choose a local notebook library or a folder of exported PDFs or images. macOS grants DaBin access to that folder. DaBin reads supported notebook files and makes separate PDF copies in its local archive. It watches for changes while connected and refreshes those copies; it does not change the source notebooks or send notebook content to a server.

The reMarkable companion's normal synchronization between your tablet and Mac uses reMarkable's account and cloud service under its own terms. DaBin does not sign into that account or connect to that cloud service. USB exports can provide an offline source folder. Unsupported page formats require a PDF export from the companion; handwriting recognition may be incomplete.

Disconnect in Settings to stop watching the folder and remove the saved access bookmark. Previously imported notes remain in DaBin until you remove them. Deleting a source notebook does not delete its saved DaBin copy. DaBin backups contain saved notebook copies but do not include the folder grant; reconnect deliberately after restoring a backup.

## Optional website previews

Fetch link previews is off by default. Turning it on contacts websites for eligible manually saved links that need a preview, including earlier manual captures, and for new manual links. Automatically captured links are never eligible for these requests. For an eligible link, the requested URL and your IP address reach the website and any servers it uses for redirects, images or icons. The website may log these requests under its own privacy policy. Only enable previews for links you are comfortable contacting.

DaBin uses Apple's Link Presentation framework for these requests. It does not send your files, notes, comments or tasks to those websites. Preview titles and images are saved locally.

Turn Fetch link previews off in Settings to stop queued requests and cancel active preview requests. This cannot undo requests already sent and does not remove previews already saved. Opening a saved link launches your browser, whose settings and the website's privacy policy apply.

## Software updates

The direct GitHub build checks for updates only when you choose Check for Updates. That request contacts GitHub, which receives your IP address and ordinary connection information under GitHub's privacy policy. DaBin does not send captures, searches, comments, reminders, file names or archive contents.

When you choose Download & install, DaBin downloads the published release package from GitHub into its sandbox. It verifies the package's HTTPS origin, exact size and SHA-256 checksum before opening the built-in installer. The installer verifies the app's code signature against DaBin's Developer ID, asks before changing the application, backs up the previous installation and leaves the capture archive in place. DaBin does not check or download updates silently. Mac App Store builds receive updates through the App Store instead.

## Reminders

DaBin asks for notification permission when you first save a reminder. Notifications are scheduled locally through macOS with a generic message, without the capture's contents. You can turn off a reminder in its record and save, or change DaBin's notification permission in System Settings.

Task focus timers are separate from system reminders. When a timer you start finishes while DaBin is running, the robot shows a visual alarm clock and a sign with the first three words of the task title. Those words are visible locally to someone viewing your screen; they are not uploaded or placed in the generic reminder notification. Pressing the robot dismisses the alarm without marking the task completed. Quiet mode and Reduce Motion stop its animations but do not hide a waiting timer alarm. Its panel requests exclusion from window capture, but this is not a guarantee against screenshots or third-party screen recording.

## Keeping and removing your data

By default, captures and saved previews stay on this Mac until you remove them. There is no cloud copy. If you enable clipboard retention in Settings, eligible inactive automatic clipboard captures move to Recently Deleted after the interval you choose. Pinned items, tasks and their attachments, project resources, reminders, named snippets and shelf items are protected. Editing or restoring an eligible capture restarts its retention interval. Clear unfiled copies uses the same recoverable removal; neither option deletes your original source files or empties Recently Deleted. Pausing or disabling Auto Capture stops new monitoring but does not delete earlier captures. Marking a task Completed keeps its original record. Minimize only collapses a capture on the board; it keeps the saved content.

Choose Move to Recently Deleted on a capture and confirm to hide it from the active archive and cancel its notification. Its original, notes, recognized text, pins, project and saved copies remain available for Undo or Restore. Recently Deleted has no automatic expiry. Choose Delete permanently there and confirm to remove its record and DaBin's saved copies, including previews and recovery copies. Permanent deletion cannot be undone in DaBin. Source files in their original locations are kept. If DaBin cannot finish removing local copies, it shows a warning and retries when you open the app again.

To remove all captures, first turn Auto Capture and Fetch link previews off, then turn off and save any active reminders. Choose Show DaBin data folder below, then quit DaBin. In Finder, move that whole DaBin data folder to Trash. Empty Trash when you are ready to permanently remove it. Do not delete only the database or individual day folders while keeping the rest of the archive.

Removing this data folder removes DaBin's capture index, archive, copied originals, previews and recovery copies together. Original files elsewhere on your Mac, exports and backups are separate and are not removed. Theme, window, robot-home and Auto Capture preferences, including the selected-folder bookmark, are stored separately and may remain. Removing the app alone may leave its local data on the Mac. Removal is ordinary file and database deletion; DaBin does not promise forensic secure erasure.

## Backups and security

DaBin uses the macOS app sandbox. Saved archive data is not separately encrypted by DaBin; your Mac's account access and disk protection apply. Backups you create, including system backups, can contain your captures. You control their retention and removal.

More → Back up archive creates a local .dabinbackup folder at the location you choose. It contains capture metadata, originals, saved previews, recognized text, notes, organization and Recently Deleted items. It does not include application preferences or screenshot-folder grants. Backup files are not separately encrypted. If you choose a folder synchronized by another service, that service may upload the backup under its own settings.

More → Restore archive backup verifies saved checksums and merges the backup into the current archive. Identical records are retained; conflicting existing records or files stop the restore instead of being overwritten. Restored future reminders are reconciled with macOS. To copy the live data folder manually, quit DaBin first. The developer cannot recover data that exists only on your Mac or delete your own backups for you.
