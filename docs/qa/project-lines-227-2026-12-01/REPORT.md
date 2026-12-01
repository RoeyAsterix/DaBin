# Build 227 — project-wide Orbit lines

Production source: `dbbd62bb2976ff8d8b9608b8422635212f7083e696ff031f4bf1bcfe5fa2db0a`. **0.4.108 (227) is installed locally and verified as Testing in Personal Testing**, with English tester notes saved and checked after reload. This follow-up applies the line design to ordinary project cards. The source and curated QA evidence are committed and pushed to GitHub.

## Behavior

Projects → Board now uses one continuous curved line from the project’s color dot to its visible top-level cards. Small endpoint dots meet image, text and task card edges. The former isolated ribbon strips have been removed, including their unused renderer. A stable 20pt gutter keeps the line outside card text, previews and controls. Folding a project removes its rail without moving the header sideways.

The thin project rail shows project membership. Saved AI producing-prompt/file connections keep their separate filled renderer and exact receipt identity. Project filtering, visible selection, Shelf actions, dragging, previews, task conversion and export scope retain their existing owners and callbacks. This change adds no input monitor, timer, service, permission or new stored user data.

## Verification

- Actual BoardView renders at 400/1024 widths in light and dark prove a single thin connected component reaches the project header and all three ordinary image/text/task card edges. Every sampled row passed (572 at 400; 585 at 1024); measured gap strokes are 1.5–2pt.
- Native selection, collapse/reopen card stability, exact image drag writers, drag-region eligibility and compact opening/wide inspector checks passed in those fixtures. The AI connector pixel proof remains independent of the outer project rail.
- The initial native campaign passed five functional suites: OrbitProjectBoardTests, ProjectWorkspaceCardTests (1,137 checks), CaptionDragTests (454), HandoffExportTests (30) and OrbitThreadConnectionsTests (9,657). The new pure project-line test initially failed compilation on an ambiguous intentionally infinite numeric literal. Typing it explicitly as CGFloat corrected only the test; all **1,872** project-line geometry checks then passed. Original failure evidence is retained, with production/archive bytes unchanged.
- Architecture guard: zero violations. Python tooling: 103 tests passed.
- Whole-app strict concurrency passed in direct and Store configurations with zero warnings/errors and unchanged production inputs.
- The mandatory native Search input gate passed all **1,873 checks**. The official local Release build passed.
- Installed version 227, production fingerprint and deep strict signature verified. DaBin reopened with Projects → Board selected, the new project-group containers present and Auto Capture still paused. Live screenshot capture returned a blank image, so visual proof comes from the independently inspected native fixtures above.
- Source and curated QA evidence committed as `d132922` and pushed to `origin/main`; the remote head matched the local source commit. This delivery-status update is recorded in the following documentation commit.
- The exported installer and the exact retained uploaded package both passed validation. Xcode confirmed upload; Apple lists **0.4.108 (227) Internal — Testing** in **Personal Testing** (two testers, 32 builds, 90 days remaining). The English tester notes match exactly after reload. Cloud export/upload restored the original keychain search list exactly, without errors.

## Native views

[Compact light view](renders/projects-400-light.png) · [Expanded dark view](renders/projects-1024-dark.png)

These are unedited native fixtures with fictional data and actual app views. A 1400pt test-window height exposes three complete cards for the pixel proof; it is not a claim about default app dimensions or a physical display’s height. Normal app windows scroll the same layout.

## Delivery scope

Target: **0.4.108 (227)** for local installation and internal TestFlight. The archive uses a fresh source-verified private project copy to avoid the known synced-folder coordinated-read lock. Its complete authored-input set, actual 267 compiler sources, app/helper symbols, internal-only metadata and strict ad-hoc preparation passed. No older executable was relabeled or reused.

Machine-local inventories, logs, renders, failure receipts and distribution proofs remain under `output/qa/project-lines-227-2026-12-01`. The installer keeps the prior app and preserves the user’s archive. Public App Review/privacy publication remain held. One physical display was available; previous large-archive zoom timing, lowest-supported-Mac battery and physical mixed-display qualifications are outside this UI change.
