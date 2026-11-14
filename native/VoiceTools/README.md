# Local English transcription and speaker detection

`DaBinVoiceHelper` is a short-lived, headless executable. The app owns recording, permissions, persistence and UI. This helper accepts a finalized local audio file (including M4A), runs English transcription and optional speaker diarization, and returns versioned newline-delimited JSON. It never records from a device. No recording audio, transcript, speaker embedding, speaker label or recording filename is uploaded. Explicit setup requests public model filenames from Hugging Face; these requests expose the connection’s IP address and requested model filenames to the download host.

The app-facing actor and shared Codable contract are `Sources/DaBin/VoiceTranscriptionService.swift` and `VoiceTranscriptionTypes.swift` in the parent native directory. The build script copies the single authored protocol into this package; the generated copy is ignored by Git.

## App integration

For an app, run `python3 native/scripts/stage_voice_helper.py --app <DaBin.app> --configuration Release` from the repository root. It places the executable and signed SwiftPM resource bundles in `Contents/Helpers`, and `VoiceLicenses` plus `voice-helper-build.json` in `Contents/Resources`. Apple treats Helpers as a nested-code location; loose documents there can prevent outer signing ([TN2206, Table 3](https://developer.apple.com/library/archive/technotes/tn2206/)). Recognized artifacts from the old data layout are migrated during incremental builds; links or unrecognized legacy contents are refused without deleting unrelated files. SDK bundles remain beside the executable for `Bundle.module` lookup and are signed before the helper and enclosing app.

For standalone QA, `python3 native/scripts/build_voice_helper.py --destination <directory>` retains its original layout with data beside the executable. Its `build_voice_helper(destination, configuration, resource_destination=...)` API and optional `--resource-destination` switch support separate data placement. Neither builder downloads model weights. The helper inherits the parent's sandbox and needs no microphone or speech-recognition permission of its own. App Store and direct builds use the same helper code.

The app's model details open `Contents/Resources/VoiceLicenses/THIRD_PARTY_NOTICES.md`. Models remain outside the app bundle, in an app-owned persistent directory supplied by the caller.

```swift
let engine = VoiceTranscriptionService()
let status = await engine.availability(modelsAt: modelsDirectory)
// Only an explicit user setup action calls this:
try await engine.installModels(at: modelsDirectory, includeSpeakers: true) { progress in
    // This callback runs off MainActor; hop to MainActor before changing UI.
}
let transcript = try await engine.transcribe(audioURL: finalizedM4A,
    modelsAt: modelsDirectory, detectSpeakers: true)
await engine.cancel() // Also cancel on app shutdown or abandoning the operation.
```

Recording and playback do not require model setup. Downloads are optional and start only from an explicit setup action; app startup, opening voice controls, recording and status checks do not install models. After setup, inference works offline and has no cloud fallback: missing models or local failures produce an error rather than sending recordings to a service.

One service permits one operation at a time. Missing models produce a clear setup error; inference never invokes the installer. Cancellation leaves the saved recording intact, terminates only the owned helper and removes its private temporary PCM conversion directory. A five-second forced-exit fallback handles a blocked native model call. The helper releases model memory when its process exits.

## Models, versions and limits

- SwiftPM dependency: FluidAudio **0.17.7**, revision `503b4bd1bbf7220882de39fe8ae6716aae4132da`. `Package.resolved` is committed. Empty dependency traits omit the optional NeMo text-normalization linkage. SwiftPM may still fetch its build artifact while resolving the upstream manifest; it is not a model download or bundled speech requirement.
- English ASR: Parakeet TDT v2, immutable revision `ee09c569f73759e6d44c9bd16766f477b2b36d39`, **464,413,247 bytes** of selected model/vocabulary payload.
- Diarization: Community-1 segmentation, embeddings and global VBx clustering, revision `df2625ac79a7ac6b65ad868fee6d80f320da4232`, **21,599,417 bytes**. Total selected payload is **486,012,664 bytes**; caches and metadata need additional space.
- `VoiceModelFiles.swift` pins each selected file's size and SHA-256 (LFS files) or Git blob SHA-1 (small files). Setup verifies all bytes before writing readiness receipts. A partial/truncated cache remains unavailable and can be repaired by explicit setup.
- ASR supports the app's Apple Silicon/macOS 14 minimum. **Speaker detection requires macOS 15+**: upstream documents a macOS 14 BNNS crash in this offline diarization path, so DaBin never starts it on 14. A request there returns an English transcript without labels and an explicit warning. macOS 14 behavior still requires validation on that OS; this host runs a newer release.
- Recordings from **0.25 seconds through 2 hours** are accepted. Both pipelines use file-based, disk-backed conversion and chunked inference. ASR concurrency is 1; diarizer embedding batches are 8. ASR models are released before diarizer models load. Global clustering retains compact features/embeddings across the file so a returning voice retains its identity; it never resets speaker IDs per audio chunk. Temporary disk use and clustering memory still grow with duration; this is not a claim of constant total memory.
- `Speaker 1`, `Speaker 2`, etc. are anonymous labels ordered by first detected speech. No identity recognition, enrollment or biometric profile is saved. Labels arise from the real neural diarizer, never from pauses. Word timings are aligned to detected turns. Uncovered words have no speaker label; overlapping detected voices are marked and require review. This is diarization, not source separation, and cannot guarantee accurate simultaneous words or perfect speaker counts in noise.

`VoiceModelStorage.configure` enables networking only for the explicit `install` command; every other command sets FluidAudio's offline mode before touching a model loader. The fixed registry is the official Hugging Face host, with immutable revisions. The pinned vocabulary is fetched explicitly to avoid the SDK's default-main fallback. SDK diagnostics are redirected away from the protocol and discarded by the app client.

## Verification

`swift test -c release --package-path native/VoiceTools` runs model-free alignment/protocol/cache tests after the build script has generated the shared contract. Tests cover returning speakers, unknown words, genuine overlap versus a sequential change, timestamp bounds and missing-model status without creating a cache.

For explicit end-to-end QA, first install models into an **isolated test directory**, then run:

```sh
python3 native/VoiceTools/Tests/run_inference_qa.py \
  --helper native/VoiceTools/.build/out/Products/Release/DaBinVoiceHelper \
  --models native/build/voice-models-qa \
  --fixtures native/build/voice-qa/fixtures \
  --output native/build/voice-qa/new-run --generate-fixtures
```

This writes fictional Samantha/Daniel speech directly to files, never plays it or accesses a microphone, and adds a single-voice control plus silence. Each inference child runs under macOS `sandbox-exec` with all networking denied. Reports include audio hashes, text provenance, expected phrases, timed segments, the exact speaker count, returning-voice identity and helper PID CPU/RSS samples. Synthetic fixtures do not certify real meetings, accents, overlap, battery use or the lowest supported Mac.

`Tests/VoiceClientProbe.swift` is a separate app-client integration probe. Compile it with the two app `VoiceTranscription*.swift` files and run with helper, model, synthetic-audio and output directory arguments. It tests missing models without downloads, cancellation, preserved source audio, temporary cleanup and reuse after cancellation.

`Tests/run_sandbox_qa.py` builds a uniquely identified, ad-hoc-signed, headless QA host around copied fixtures. Pass `--helper`, `--models`, `--audio` and a fresh `--output`; add `--network-client` for the relevant production parent entitlements. The default parent has no network-client entitlement and explicitly verifies OS network denial. Both variants launch the helper with exactly sandbox + inheritance entitlements, validate model status, actual transcription/diarization, unchanged audio and temporary cleanup. No microphone or GUI is used. Resource bundles under `Contents/Helpers` must be signed before the helper and enclosing app. Do not wrap the App-Sandbox-signed parent in sandbox-exec: macOS can trap during nested sandbox initialization before main. The separate ordinary helper QA already uses sandbox-exec for network denial.
