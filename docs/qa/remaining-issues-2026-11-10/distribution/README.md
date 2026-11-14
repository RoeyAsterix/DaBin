# DaBin 161 — current unsigned archive04

Archive04 built successfully from source `3852e5cacfcbb1591ba607f77d99452470887a1ca76607d1e7c0301deb4c90d5` on 10 November 2026. It includes the bounded voice quit, project-filter/cache work, Plus/voice-detail accessibility containment and recorder visibility cleanup. **It is unsigned, uninstalled, not uploaded and not an uploadable distribution package. Release acceptance remains false.**

- Version/build: **0.4.105 (161)**.
- Archive: `/Users/roeylibfeld/Documents/ChatGPT/DaBin/git-restore-2026-10-12/source/native/build/testflight-161-prepared-04/DaBin-0.4.105-161-unsigned.xcarchive`.
- Packaging: **57 checks passed**; all 241 bound source/project/config inputs, plan, runner and Info stayed unchanged.
- App/dSYM UUID: `052446FC-BA84-3B3F-BCEC-1BD4917F9E8C`, matching.
- Application executable SHA-256: `7cd542606bff50d8bf5662ca17662b3260fab67c89be9039d8033d1c912b451f`.
- Speech helper SHA-256: `7d0688efdb85654ccd66c046a658dc34ba8ec292f04600990cdf17d404ebf8dd`; unchanged from the prior genuinely offline-tested helper. This byte reuse does not establish new live audio or minimum-OS qualification.

[Archive receipt](unsigned-archive-evidence-04/archive-receipt.json) · [Validation summary](unsigned-archive-evidence-04/validation-summary.json) · [Current QA/open gates](../REPORT.md).

## Before distribution

1. Retain the unresolved zoom budget and canonical VoiceUI hover failure; finish actual pointer task drops/hover, live audio, minimum-supported hardware/OS and installation qualification.
2. Resolve **Xcode → Settings → Accounts** and available Apple signing identities. The last actual Apple export returned “No Accounts” and no Mac App Distribution identity; this campaign did not perform a new signing retry.
3. Prepare a fresh reviewed export plan bound to **archive04** and its exact inputs. The earlier export plans and archive03 are not current-source distribution evidence.
4. Validate the actual Apple-signed app, helper, entitlements, installer contents and source identity, then separately verify an authorized TestFlight upload/processing. No public App Review submission is implied.

## Provenance and retained history

`UNSIGNED_ARCHIVE_PLAN-04.json`, `Final-Store-Info-04.plist`, `SEALING-04.json` and `build_unsigned_archive04.py` describe the executed unsigned workflow. The runner uses the reviewed canonical owned-process watchdog and explicit signing-disabled Xcode arguments. No Apple keys, provisioning changes, keychain edits, installation, upload or public submission occurred. Existing destinations are refused; never remove evidence to bypass that guard.

Archive03 and its exact receipt remain historical source `1b6ff94a…`; [its original README](ARCHIVE03_README.md) is retained. Archive01/02 and failed export001/002/003 records also remain intact. Any later source change requires a new plan and artifact.
