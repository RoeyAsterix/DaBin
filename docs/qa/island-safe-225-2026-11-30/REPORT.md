# Build 225 — menu-bar-safe island robot

The placement fix is implemented, independently reviewed and qualified against frozen production source `f7d0f1f0a576f61a09fce232e89226f038b181c4863750b57db45cb4b0700e48`. Build **0.4.108 (225)** is installed locally, its application changes are pushed to GitHub, and the build is available in internal TestFlight’s **Personal Testing** group with status **Testing**. Tester notes were saved and verified exactly after reload.

## Behavior

Camera-island mode keeps the robot centered below the physical housing and the macOS menu-bar exclusion area. The full native panel, visible artwork and interactive region use the same bounds. Recording signs, voice recorders, reminder clocks and capture reactions follow that rule. Opening and closing stages also clip their padding to the protected area. Current artwork size and corner preferences are preserved.

The safe edge accounts for the physical housing, visible screen frame and top safe-area inset, including auto-hidden menu bars and displays with nonzero origins. Invalid camera facts are rejected. A display with no usable content area fails closed instead of placing a panel over reserved controls. Temporary transition constraints clear when settling or shutting down.

This build includes the preceding architecture work: explicit service lifecycle, unified voice disposal, synchronized search cache ownership, audio queue ownership, selective native presentation and automatic architecture guards. Menus release keyboard ownership at logical close while their visual transition finishes.

## Verification

- Independent geometry/ownership review: passed, including negative/invalid geometry, stale display metrics, safe transition staging and cleanup.
- Direct and App Store complete strict-concurrency checks: passed with zero warnings and zero errors.
- Twenty affected native suites qualified. The initial final-source run passed 18 of 20; two old expectations conflicted with the new reserved-area policy. Those test expectations were updated without changing production bytes, and both suites passed their follow-up run. Original failures remain in the evidence.
- Native Search: 1,873 checks passed in each distribution configuration, including the official local-build typing gate. Python tooling: 103 tests passed.
- Native render review: all seven light/dark approach poses retain the same artwork size beneath the island; recording signs and transition frames are covered by the native suites.
- Local Release installation: passed, with the previous app retained under `~/Applications/.DaBinBackups`. Installed version, source fingerprint and deep strict signature match; the genuine installed app opened and its workspace hid normally. The hidden approach-only state leaves no on-screen app panel; native fixtures exercise visible robot states without changing user preferences.
- Git: application/source commit `a897d427c45509364bf6fd87a0a4c2b0c51f9827` pushed to `main`; GitHub remote head verified. All 330 production and 192 Swift test blobs in that commit match the frozen candidate exactly. Curated documentation and required guide assets are included; private QA/signing artifacts are excluded.
- Apple distribution: corrected internal-only export passed the strict installer/payload/entitlement/symbol checks. Xcode confirmed upload of build 225; the exact retained submitted package was separately validated successfully. Every bounded cloud-signing operation restored the exact original keychain search list. The first failed archive-side metadata validation is preserved.
- Personal Testing: build **0.4.108 (225) Internal** verified as **Testing**, expiring in 90 days, in the existing two-tester group. Build-specific English tester notes were saved, reloaded and compared exactly. Apple build/delivery ID: `159a21e5-da4e-4785-a78f-f8eede4f3f7e`. The exact submitted package SHA-256 is `fddc6135e5f74eeb2a93f1897af47c1e04b7c581dea71e3d790259dc506d0f32`.

The normal Xcode archive attempt compiled the current build but failed when helper staging encountered Xcode’s `/tmp` alias. Its failed evidence is retained. A new private archive was assembled from that exact current executable and retained compiler objects, with freshly generated matching main/helper symbols and helper staging through the resolved path. No previous-build executable was reused. The first distribution validation then caught missing archive-side internal-only metadata; a new archive copy adopted Xcode’s exact exported internal-only Info bytes. Production code, resources, helper and symbol identities remained unchanged.

Machine-local receipts, compiler/native logs, render evidence and the source inventory are retained under `output/qa/island-safe-225-2026-11-30` outside the published source tree. Tests use fictional content and private pasteboards. The installer retains a backup and preserves the user's archive.

## Scope

The target is **0.4.108 (225)** for the local Mac and internal TestFlight. Public App Review, privacy certification and support-form delivery remain separate. The repository’s public listing metadata describes the held build-218 draft; this internal delivery does not certify it as a build-225 submission packet. One physical Mac/display is available; synthetic display cases extend geometry coverage without claiming physical mixed-display qualification.

The previously recorded large-archive zoom timing budget is not requalified by this placement change. Lowest-supported hardware, battery and wider-device results remain separate release qualifications.
