# Build 226 — connected AI files and consistent task controls

The app views are implemented and tested against production source `c5e7e38329be19acfd38017f961d7746a16e50ad16f708737c7bc9b9ad2a4948`. Build **0.4.108 (226)** is installed locally and its source is pushed to GitHub. Apple accepted the internal TestFlight upload and the exact submitted package passed validation. Build **0.4.108 (226) Internal** is verified as **Testing** in **Personal Testing**. Tester notes were saved and compared exactly after reload, following restoration of Apple’s browser session.

## Behavior

Project threads now show one continuous filled connection from the selected file to its saved producing prompt and the other mounted files from that turn. Opening a file’s full conversation retains the same connected presentation in Orbit and Bubble. The selected turn measures its preview and prompt together; surrounding history remains lazy. Earlier/later exchanges keep their own relationship groups. A missing prompt, another project’s item or an ambiguous layout never acquires an invented connection.

Connections occupy a dedicated leading gutter and ignore pointer/keyboard input. The card does not move sideways when its thread opens. The project color supplies the ink through the existing contrast correction. Preview, selection, original files, version approval, task conversion, native dragging and filtered export keep their original capture identities.

Tasks use one action-button family for planning, focus, comments, reminders, attachments, AI-file actions, approval and handoff. Normal commands and icon commands share the same contour, type, border and hover/press behavior; regular targets are at least 38pt and compact/icon targets at least 32pt. Primary, selected and disabled states retain meaning. Completion switches, selection dots and checkboxes remain state controls. Existing actions, shortcuts and menu focus ownership are preserved.

## Verification

- Final-source direct native campaign: **12/12 suites passed** — AI conversation, Orbit projects, project cards, task cards, planning, comments, calendar, focus, attachments, handoff/export, menus and connection geometry.
- Additional Orbit task campaign: **16 checks passed** for project grouping, collapse, selection, inline detail, completion and the wide inspector.
- Connection geometry: **9,657 checks passed**, including exact group identity, continuity, actual edge joins, text avoidance, invalid/ambiguous bounds, reverse preview-first order and responsive sizes.
- Actual BoardView bitmap checks: continuous connections reached both actual file and prompt edges at 400/1024 widths in light and dark. The four fixtures each passed all 284 sampled rows. Existing native selection, drag writers, scope/filter and anchor-stability checks passed.
- Task planning: 481 checks; comments and draft retention: 106; task attachment drops: 70; standard task cards and toolbar: 1,236; project cards: 1,137; themed menus: 61; calendar: 95; task focus: 91; handoff/export: 30. These counts are scoped assertions, not claims of exhaustive device qualification.
- Whole-app strict concurrency: passed in direct and Store configurations, zero warnings/errors. Architecture guard: zero violations. Python tooling: 103 tests passed.
- Official local Release build passed. Its mandatory native Search input gate passed all **1,873 checks** across Projects/Tasks/Captions, Day/Week, native typing/paste, scope, navigation and reopen behavior.
- Local installation passed. Version **0.4.108 (226)**, the exact production fingerprint and deep strict bundle signature were verified. The previous app was backed up, the genuine installed app opened, and live Orbit Tasks navigation succeeded without changing captures or Auto Capture preferences.
- Git: code commit `3e1c870` pushed to `main`; remote-head verification recorded locally. All 332 production and 193 Swift test files in the reviewed index match the frozen source. Raw QA, signing and private review data are excluded.
- Internal TestFlight: Xcode confirmed upload of **0.4.108 (226)**. Both exported and exact retained submitted packages passed the strict installer, payload, entitlement and symbol checks. Exact uploaded-package SHA-256: `b7217768651dcdc28bb8974ba736b7d82a537554d117ec202ceabc55e1e274ce`. After the user restored Apple sign-in, build **0.4.108 (226) Internal** was added to the existing two-tester **Personal Testing** group and verified there as **Testing**, expiring in 90 days. The group shows 31 builds. English tester notes were saved and compared exactly after reload. Apple build ID: `032aaf07-a6ec-4a1b-a32d-a743469cce31`. The earlier browser-authentication failure remains in the local evidence. Original keychain discovery was restored exactly after each bounded cloud-signing operation.

The original 11/12 campaign caught a compact earlier-history regression. It was fixed before the two subsequent 12/12 campaigns. Visual review then caught AI-file action links and an attachment badge still using their old task style; the final task-context cleanup is included in the last complete campaign. Those earlier attempts and their original logs are retained.

The final Store archive was compiled by ordinary Xcode from a fully verified private project copy. Xcode’s coordinated read of the synced canonical project stalled before compilation; that attempt was stopped and retained. Every authored copied file and the exact compiler source list were checked against the frozen source. A post-build verifier initially treated SwiftPM’s generated cache alias as an authored-source symlink; the original failure evidence is retained alongside a separate completion proof that permits only that cache alias while preserving authored-source, app/payload, symbols and signature checks. No earlier executable was relabeled or reused.

## Native views

These unedited native fixture captures use fictional data and the actual app components, not a separate mockup. They are QA views, not a refreshed public App Store media packet.

[Connected project thread](renders/thread-400-light.png) · [Task detail and comments](renders/task-actions-400.png)

## Delivery and scope

Target: **0.4.108 (226)**, local installation and internal TestFlight. Machine-local source inventories, logs, native images, bitmap results and signing/upload receipts remain under `output/qa/ui-connections-226-2026-12-01` outside the published source tree. Installation retains the prior app and preserves the user’s archive. Distribution remains internal-only.

One physical Mac/display was available. Width, text-size, light/dark, filtering, copying, file identity and fixture input checks are scoped to these native tests. This change adds no service, permission, analytics or continuous animation timer. Public App Review and privacy certification remain held; the earlier large-archive zoom timing budget, lowest-supported-Mac battery and physical mixed-display qualification are not requalified by this UI correction.
