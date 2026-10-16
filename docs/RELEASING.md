# Releasing DaBin

## Current candidate — 0.4.81 (137)

The current [QA report](qa/app-store-readiness-2026-10-16/REPORT.txt) and [materials pack](app-store/submission-pack-0.4.81-137-2026-10-16/README.txt) replace older candidate handoffs for new work. DaBin will be completely free, with no ads or in-app purchases. Price is an App Store Connect decision recorded in the pack; it has not been changed online by this preparation.

1. Resolve the current functional/performance failures and keep the final production/resource hashes frozen. Run all registered Release Store suites, mandatory native search-input checks, packaging and enforced Sandbox verification. Preserve failed and interrupted reports.
2. Complete owner legal/support/review fields, rights and current Connect questionnaires. Publish the prepared current privacy policy and verify exact public/bundled parity. Eight fictional-data PNGs are in the current pack; compare them with the exact signed candidate before upload.
3. In the generated Xcode project, use the existing DaBin scheme, Release Store configuration, bundle `com.dabin.mac`, team `8QG4967CSU` and the incremented build. Archive using installed signing assets through the normal Xcode signing workflow. Do not export keys or substitute a direct/ad-hoc app. `scripts/build_store_candidate.py` provides an isolated unsigned compile/preflight only.
4. Validate the exact signed archive/package in Organizer. Exercise its clean install, upgrade/data recovery, permissions, search/tasks and supported OS/hardware. A synthetic core or ad-hoc Sandbox fixture is separate evidence.
5. Deliver through Xcode or Transporter only under explicit upload authorization, then verify processing and the exact version/build in Connect. Choose internal TestFlight testing or public review according to the owner's instruction; neither source publication nor the materials ZIP performs these steps.

Current source preparation does not authorize a Git push, policy publication, upload, account change or public release. The historical signing handoffs below are tied to their original source/build and must not be used as current-build attestations. Rich notes require build 136 or newer; downgrading after rich-note edits can lose fields in older workspace writers and is unsupported. Keep a verified current-format backup.

## Historical internal TestFlight handoff — build 98

Use the existing App Store Connect record 6815956446, bundle `com.dabin.mac`, signing team `8QG4967CSU` and Personal Testing internal group. Increase the build number; preserve archive paths, models, preference keys and forward data compatibility. Git publication does not upload an Apple binary.

For the historical 0.4.43 (98) candidate, the exact source/configuration freeze and qualified validation are under `qa/testflight-upgrade-0.4.43-98-2026-10-06/`. Eleven selected Store suites and a network-denied old 86→98 fictional archive/save/two-reopen fixture pass. The last signing attempt stopped at CodeSign awaiting protected signing-key access; upload and internal availability remain unverified.

1. Confirm `status.json`, `validation-summary.json` and all pinned source/project/signing inputs are current. Do not change frozen production inputs after testing.
2. Run `Prepare DaBin TestFlight Update.command` from that campaign locally. Complete any protected Keychain authentication yourself. The helper uses installed signing assets, writes a fresh archive under the local Xcode Archives directory, verifies final identity/source/configuration and never uploads or changes authentication settings.
3. After the signed archive passes validation, distribute the exact0.4.43 (98) through Xcode to TestFlight for internal testing. Preserve its version/build and use the existing app; do not create a second app or submit public App Store review.
4. Verify actual upload success, Apple processing, required compliance answers and build assignment to Personal Testing. A prepared or compiled local app does not establish tester availability.
5. Before each Mac updates, choose DaBin **••• → Back up archive…**. In TestFlight choose **Update**, keeping the existing app/container. Check existing captures, projects, tasks, attachments and drafts afterward. Each Mac keeps its own local data; an Apple account does not sync it.

Build86 reads schemas through 10; current captures save schema 11. Do not select 86 after newer saves. Keep the pre-update backup for recovery. Physical TestFlight upgrade acceptance remains a separate gate from the synthetic fixture.

The direct channel and Mac App Store are separate builds. The standalone build enables `DABIN_DIRECT_UPDATES` and embeds `DaBin Update.app`. The generated Xcode Release configuration does neither; a Mac App Store build must use Apple’s update channel.

## Direct GitHub release

1. Increase `CFBundleShortVersionString` and the monotonically increasing `CFBundleVersion` in `native/Resources/Info.plist`.
2. Update `CHANGELOG.md`, create `docs/RELEASE_NOTES_VERSION.md`, and update user-facing guides and privacy text for behavior or data-flow changes.
3. Regenerate and verify the Xcode project so every new Swift source is present:

   ```sh
   cd native
   python3 scripts/generate_project.py
   python3 scripts/generate_project.py --check
   ```

4. Run full QA in an unlocked macOS session. For robot-placement or motion changes, cover real built-in camera-island geometry, no-island display fallback, all interaction/result states, hidden-state cleanup and Reduce Motion.
5. Confirm that the release Mac has an unexpired **Developer ID Application** certificate and a `notarytool` keychain profile. The profile must already contain the Apple notarization credentials; keep credentials out of the repository and command history. List the available signing identities with:

   ```sh
   security find-identity -v -p codesigning
   ```

   The public packager accepts only the exact `Developer ID Application: … (TEAMID)` identity. Apple Development, Apple Distribution, and ad-hoc identities are refused.

6. Build the optimized direct app, then run the fail-closed public distribution packager:

   ```sh
   cd native
   ./scripts/build.sh

   python3 scripts/package_notarized_distribution.py \
     --identity 'Developer ID Application: OWNER (TEAMID)' \
     --notary-profile DaBin-notary \
     --guide ../output/pdf/DaBin-Quick-Guide.pdf \
     --output-directory ../output/notarized/vVERSION
   ```

   The script first binds the Release app, embedded updater, architecture, deployment target, versions and executable bytes to the fresh build receipt. It signs the embedded updater first and the outer DaBin app second, always with hardened runtime and a trusted timestamp. It submits one archive containing the complete outer app through `notarytool`, waits for an `Accepted` result, staples the outer app, and checks the nested signature plus outer `stapler`, `spctl`, and `syspolicy_check` results. It repeats the outer signature, ticket, executable hashes and launch-policy checks after both `ditto` ZIP round trips. The round-tripped embedded updater then installs that exact update ZIP twice into an isolated destination; the packager verifies the replacement backup and checks the installed and backed-up apps through the same signature, ticket and policy gates. A private sibling staging directory is published only through exclusive atomic rename after every gate passes, so a concurrent destination is preserved.

   The verified output directory contains:

   - `DaBin-VERSION-Update.zip`, the package consumed by DaBin's built-in updater
   - `DaBin-VERSION-AppleSilicon.zip`, the first-install package containing `DaBin.app`
   - `DaBin-update.json`, whose size and SHA-256 describe the exact update ZIP
   - `DISTRIBUTION-ATTESTATION.json`, which records the signing team, notarization submission ID, artifact hashes, and successful gates

7. Stage the verified packages with their permanent aliases:

   ```sh
   python3 scripts/stage_release_assets.py \
     --update ../output/notarized/vVERSION/DaBin-VERSION-Update.zip \
     --standalone ../output/notarized/vVERSION/DaBin-VERSION-AppleSilicon.zip \
     --manifest ../output/notarized/vVERSION/DaBin-update.json \
     --attestation ../output/notarized/vVERSION/DISTRIBUTION-ATTESTATION.json \
     --guide ../output/pdf/DaBin-Quick-Guide.pdf \
     --notes ../docs/RELEASE_NOTES_VERSION.md \
     --output-directory ../output/releases/vVERSION
   ```

   The staging tool verifies the manifest, notarization attestation, signed executable hashes, updater-installation QA and exact package hashes before creating byte-identical `DaBin-Latest-Update.zip` and `DaBin-Latest-AppleSilicon.zip` aliases. It refuses to replace an existing staging directory.

8. Commit the exact source and documentation, tag that commit `vVERSION`, and push both.
9. Create a GitHub Release for the tag with these assets:

   - `DaBin-VERSION-Update.zip`
   - `DaBin-Latest-Update.zip`
   - `DaBin-VERSION-AppleSilicon.zip`
   - `DaBin-Latest-AppleSilicon.zip`
   - `DaBin-update.json`
   - `DISTRIBUTION-ATTESTATION.json`
   - `DaBin-Quick-Guide.pdf`
   - `RELEASE_NOTES_VERSION.md`

   Upload every file from `output/releases/vVERSION` in the initial release command and publish it as a normal, non-prerelease release. The macOS repository workflow downloads the exact versioned packages, requires the attestation, verifies hashes and updater QA, reapplies signature, ticket, quarantined Gatekeeper and system-policy checks, and only then recreates the two stable aliases. A manual workflow run can repair a release that already satisfies those gates. A workflow failure is a release failure and must be resolved before announcing the download.

10. Verify that all four permanent URLs return HTTP 200 without authentication:

   - `https://github.com/RoeyAsterix/DaBin/releases/latest/download/DaBin-update.json`
   - `https://github.com/RoeyAsterix/DaBin/releases/latest/download/DISTRIBUTION-ATTESTATION.json`
   - `https://github.com/RoeyAsterix/DaBin/releases/latest/download/DaBin-Latest-Update.zip`
   - `https://github.com/RoeyAsterix/DaBin/releases/latest/download/DaBin-Latest-AppleSilicon.zip`

   Confirm that each stable ZIP is byte-identical to its versioned asset, that the manifest size and SHA-256 match the versioned update ZIP, and that both packages match the post-sign executable hashes and artifact hashes in the distribution attestation. The packager separately proves that the pre-sign source matched the build receipt. `/releases/latest` follows the newest non-draft, non-prerelease GitHub release, so do not mark a release latest until these checks pass.
11. Download the public ZIP from GitHub on a clean macOS account, extract it normally, and repeat `codesign`, `stapler validate`, `spctl --assess --type execute`, and `syspolicy_check distribution` on the downloaded `DaBin.app`. Then complete a fresh install and an in-app replacement without changing macOS security settings.
12. In the installed app, open **Settings → Get updates** and check the live feed.

Never edit `DaBin-update.json` after packaging. Rebuild and create a new version if the application or archive changes. Do not reuse a tag or overwrite a published asset.

## Local package QA

`UpdateTools/package_update.py` and `scripts/package_standalone.py` remain local test packagers. They can exercise the installer and ZIP layouts with an ad-hoc build on the current Mac, but their output is not a public release artifact and must not be uploaded to GitHub Releases. Their manifest and README intentionally disclose the ad-hoc, unnotarized status.

Run their focused local checks when changing installer behavior. Run the public distribution script above for every package offered to another Mac. It provides no `--skip-notarization`, `--ad-hoc`, or force-output option; rejected notarization, missing tickets, wrong signatures, failed Gatekeeper assessment, failed distribution policy, existing output, and stale builds all stop before delivery.

The public pipeline's offline refusal and command-construction tests do not contact Apple:

```sh
cd native
python3 -m unittest -v Tests/test_notarized_distribution.py
```

## Distribution status

Only artifacts produced by `package_notarized_distribution.py` and independently rechecked after download qualify for direct public distribution. Never advise a user to bypass or disable Gatekeeper. A verification failure is a release failure.
