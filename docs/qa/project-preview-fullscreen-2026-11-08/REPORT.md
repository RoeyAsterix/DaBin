# Projects preview full-screen activation — 8 November 2026

Candidate: **0.4.103 (159)**. Installed baseline at the start: **0.4.102 (158)**.

## Reproduction

The user identified the expand arrows on an image/PDF preview. The existing arrows belong to `TaskAttachmentPreview`, used for image/PDF captures converted to tasks and reminder follow-ups, including those opened from Projects. The project thumbnail, workspace expand control and separate Extended View menu are different actions and were not redesigned.

The strengthened native test opens a fictional project card into its saved media task, then presses the actual preview action. Against unchanged build-158 production source, `baseline-native-admission.json` fails at the reader's foreground/input contract:

```
Before: appActive=false, origin visible=true, key=false, nonactivating=true
After expand: one reader, visible=true, key=false, appActive=false
```

The reader object existed, but did not acquire app activation or keyboard focus. The old test only checked button geometry and a separately instantiated presenter's frame; it did not activate the real arrow or check the resulting foreground reader.

`baseline.json` preserves an earlier fixture-admission failure before button activation. The corrected fixture runs before direct presenter lifecycle tests, orders its own panel without requesting key status, and verifies genuine inactivity. That setup failure is not product-reproduction evidence.

## Fix

`TaskMediaFullScreenPresenter` uses one activation/presentation path for first opening and re-showing. A passive native marker supplies the preview's actual weak host window, avoiding a global key-window guess. The reader selects that host's display, refreshes its return destination, and retargets an existing reader if the host moved. Display-change refitting uses AppKit's current window screen rather than the first intersecting display in enumeration order.

The reader still hides when switching apps, closes with Close/Escape/Command-W, and releases its content and display observer. The host marker is invisible, noninteractive and does not publish view state. File storage, task metadata, draft persistence and normal capture/Extended View presentation are unchanged.

## Qualification and delivery

Five focused suites have passed on the same 179 production source/resource inputs:

| Suite | Passed checks | Receipt |
| --- | ---: | --- |
| ProjectWorkspaceViewTests | 1,042 | `fixed-regressions.json` |
| ProjectWorkspaceCardTests | 1,012 | `fixed-regressions.json` |
| RobotWindowTransitionTests | 124 | `fixed-regressions.json` |
| TaskCommentsPresentationTests | 74 | `fixed-regressions.json` |
| DetailPreviewInteractionTests | 195 | `live-pdf-window-2.json` |

The first four are individual suite passes within a failed invocation, not a claim that `fixed-regressions.json` passed overall. Its new image-pixel assertion compared rendered, color-managed pixels to raw construction values. The corrected assertion compares decoded source and rendered pixels in the same device color space, retaining the 0.08 tolerance and opacity requirement. `pixel-diagnostic-1.json` preserves the pixel investigation. Diagnostics 2 and 3 preserve an inactive-state setup failure: `deactivate()` alone left the accessory QA process active. Hiding and unhiding only the QA process without activation establishes the required inactive starting state; the test still requires the reader to become visible, active and key after the actual arrow action.

The passing flow starts in a real Projects board, opens fictional image/PDF tasks, activates the actual expand arrows, verifies image pixels or exact PDF URL/two loaded pages, reopens the retained reader, and closes with Close/Escape/Command-W. It preserves the selected task, unposted comment draft, saved original, route, workspace size and zoom. The real native PDF mouse action is window-local event delivery; it does not certify physical cross-application pointer delivery.

Only one distinct attached display (1512 × 982 points) was available in the final run. The test records physical screen frames, so it does not claim a completed two-display move. Image pixels were visually inspected. Cached PDF screenshots omit PDFKit tiles. The final opt-in check captured only the actual fictional reader window via WindowServer: the full purple first page and blue second page are visible, with the correct 1/2 and 2/2 controls, after using Next. Both 3024 × 1964 captures were visually inspected. Receipts and images are under `native/live-pdf-window-2/`. `pixel-diagnostic-4.json` remains the earlier 188-check functional pass; `live-pdf-window.json` retains a capture-helper compile failure, corrected with the existing Data-based bitmap initializer before the final 195-check pass.

The mandatory exact-source Search gate passed **1,575** checks (`search-build-gate.json`) before the successful Release ARM64 build. It covers permanent search across Projects/Tasks/Captions/Day/Week, native typing/editing, private paste, calendar/detail Back, and reopening. The two-display search case remained unavailable. The source-bound build receipt is `build-receipt.json`; production inventory fingerprint: `fda0798836a356b83d0df6dc9a301ba18acc56a474ca68de0c19265f34d24816`.

Only `TaskAttachmentPreview.swift` and the version/build in `Info.plist` changed in production inputs relative to the exact installed-158 source snapshot. Previous robot-click and comments changes remain included. The build preserves its existing `WorkspaceZoom.swift:20` actor-isolation warning; native NSTableView reentrancy warnings also remain recorded. This focused fix does not replace full-product, minimum-hardware, physical drag, timing or App Store qualification.

These six individually attributed suite results total **4,022 passed checks**, without adding duplicate diagnostic reruns. `git diff --check` also passed.

## Installed local app

**0.4.103 (159)** is installed and running at `/Users/roeylibfeld/Applications/DaBin.app`. The installer preserved build 158 at `/Users/roeylibfeld/Applications/.DaBinBackups/20261108-200019-388991bb.app`; it did not modify the archive. The app and updater executable/Info hashes match the build, and strict deep signature verification passed. This is local ad-hoc signing, separate from Apple distribution signing.

The newly launched process was PID 34216, started 8 November at 20:00:44 local time. Native accessibility smoke verification observed the loaded workspace, available Search field, responsive Projects navigation, and Auto Capture still paused. No user records were edited.

Delivery directory: `/Users/roeylibfeld/Documents/ChatGPT/DaBin/project-preview-159-2026-11-08/`. It contains the exact source snapshot, a 205-input snapshot verification, build receipt, installation verification and previous source-pointer text. The authoritative workspace pointer is `/Users/roeylibfeld/Documents/ChatGPT/DaBin/LOCAL_APP_SOURCE.txt`.

No Git commit/push, TestFlight upload or App Store change is part of this fix.
