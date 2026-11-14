# Task comments redesign — 8 November 2026

Candidate source: **0.4.102 (158)**. Installed baseline at the start of this task: **0.4.101 (157)**.

## Change

Task and reminder-follow-up pages show the saved comment thread directly below their primary content, followed by Add comment. Comments no longer depend on expanding an optional-details panel. Comment cards retain dates, text selection, Edit and Delete. New replies are composed on demand; pending drafts and edits reopen automatically. Close keeps an unposted draft and releases the hidden native editor's focus. Successful Post/Save returns to the thread. Delete confirmation and Undo remain mounted independently of composer visibility.

The shared capture panel uses an explicit inline presentation option for task pages. Ordinary capture inspectors and Extended View retain their panel layout. No comment schema or storage migration changed. Existing append/edit/delete/restore transactions remain the persistence owners.

## Verification status

- Swift parsing and whitespace checks passed for the changed production files.
- Focused Release tests passed: `CaptureAnnotationTests` (96 checks) and `CommentDraftArchiveTests` (46 checks), including legacy comments, edit/delete/Undo, failed-save rollback, restart/backup and pending draft identity. Exact receipt: `model-tests-native-compiler.json`.
- The initial sandboxed compiler invocation could not start Xcode's SwiftUI macro helper. Its failed receipt is preserved as `model-tests.json`; the permitted native-compiler invocation compiled successfully and ran the two suites.
- `TaskCommentsPresentationTests` passed 74 native checks at 400 and 1,000 points: source/thread reading order, initial editor visibility, Add/Post/Edit, exact pending-text retention, Close releasing focus, task switching, failed saves, retry and repository reload. Receipt: `comment-ui-visible-contract.json`. The compact and wide native screenshots were visually inspected.
- `CardDeletionInteractionTests` passed 207 checks including comment confirmation/Undo while the composer is closed; `CaptionDragTests` passed 227 checks for independent editing/drag controls. Receipts: `comment-ui-tests.json` and `navigation-and-workspace-tests.json`. Those multi-suite invocations contain other failures; they are not overall passes.
- `CaptureDetailNavigationTests` passed 1,270 checks including compact/wide layouts, multiple zoom settings, native draft/selection retention, full-page controls and Back/Forward scroll restoration. Receipt: `navigation-contract-final.json`.
- `WorkspaceWindowTests` progressed past the redesigned comment resize checks, then failed the Explorer incoming-capture stationary-position assertion. Preserve this wider-suite failure; it is not a comment-suite pass or an established attribution to these changes. It remains unqualified.
- `TaskExternalAccessibilityTests` failed before opening the task because its external AX client did not expose the fixture card. The Mac was locked, confirmed twice by the desktop tool. External accessibility and live desktop validation remain pending an unlocked session; the failure is preserved in `navigation-final.json`.
- At the end of the comments-only run, native Search input and local installation were pending. The later combined update below supersedes that delivery status; the gate was not waived.

The existing build-157 timing, physical drag/media and reference-hardware qualification gaps are outside this presentation change and remain open. No App Store/TestFlight upload, submission or Git push is part of this task.

Six individually attributed suites passed 1,920 checks across the receipts above; this is not a full-product QA pass. `candidate-status.json` preserves that comments-only checkpoint's source fingerprint and installed baseline, and links to the newer combined delivery status. No receipt reported source changes during its invocation.

## Combined update with the island-click fix

The [island-click report](../island-click-2026-11-08/REPORT.md) owns the current combined-source qualification and installation status. **Build 158 is now installed and relaunched locally**, with a rollback copy of 157. On that source, task comment presentation (74), annotation storage (96), draft recovery (46), detail navigation (1,270), workspace interaction (950) and native own-process accessibility (3,038) passed. The earlier Explorer insertion issue did not reproduce with the unlocked desktop and stable viewport width; its failed evidence is retained. The accessibility suite used its default own-process mode, not a separately launched AX client. The final local build's native Search gate also passed 1,575 checks.

## Test-contract corrections

Initial visual failures were retained. The new offscreen fixture needed the established own-process AX initialization before SwiftUI exposed its hierarchy. SwiftUI coalesces the inner thread identifier into the task's outer `detail-pane-comments` container, so the test verifies that container and the actual saved cards. The mounted hidden editor can extend an AX container's union bounds; reading order therefore checks the last visible Add/Post action against Reminder as well as source-to-thread order. Native screenshots confirmed the visual order.

Older resize/history assertions assumed Comments was an expandable option and treated a capture ID as a newly saved comment ID. The revised fixtures open Add before staging a reply, use the saved entry's real identity, and verify the persistent thread separately from the independently expanded Plan/Reminder controls. Storage, native text, geometry, focus and recovery checks remain enforced.

## Native previews

- [Compact task, 400 points](native/task-comments-400-initial@2x.png)
- [Wide task, 1,000 points](native/task-comments-1000-initial@2x.png)
- [Saved comments after post/edit/retry](native/task-comments-400-saved@2x.png)

## Regression scope

New `TaskCommentsPresentationTests` covers the actual native task screen at compact and wide sizes with fictional data. Existing navigation, deletion/Undo, workspace resize, drag-control and external accessibility expectations have been updated to distinguish the persistent thread from the optional composer. Comment storage and recovered drafts are checked by `CaptureAnnotationTests` and `CommentDraftArchiveTests`.
