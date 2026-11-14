# Projects workspace QA

The local development revision adds drag-and-drop project ordering and simplifies the Projects toolbar. The App Store package for 0.4.107 (168) describes the previously delivered TestFlight binary.

## Behavior under test

- Drag a project's grip above or below another project in Manage Projects. Drop outside the list or press Escape to cancel. Option–Up/Down or the row's accessibility actions move one position.
- Drag in a filtered list and check the hidden project slots. Reopen DaBin, rename the moved project, archive and restore it, then restore a backup. The project picker follows the saved order.
- Open the folder from a named project, All Projects and Unfiled. Test Finder declining the request. Check the clipboard and shelf subviews and existing saved pinned-only preferences.
- Select a card, then copy or export the selection. Check Command-A with a focused card and in a text editor. The always-visible total and Select all row is removed from Projects. Drop files or use Command-V to paste.

## Results

The final storage and recovery run passed seven App Store Release suites on unchanged inputs. Native input tests reproduced the original row's drag failure and verified the replacement grip with both app-local events and WindowServer pointer events. The compact toolbar passed geometry checks at 320, 360 and 400 points, with 75%, 100% and 200% zoom. All three sizes preserve a direct folder button. A 1,002-item native fixture emitted an AppKit table-layout reentrancy warning during resizing. The fixture completed. These runs cover the Projects changes on this Mac.

[Storage and recovery](storage-and-recovery.json) · [Native drag results](drag/verification.json) · [Compact toolbar measurements](compact-geometry.json) · [Six rendered visual proofs](../project-toolbar-order-2026-11-11/visual-verification.json)

The final local app passed **13 targeted native suites** across runs with matching production source. Twelve used the App Store Release configuration and one used Direct Release for native keyboard search. The full named-project suite passed 1,195 checks after updating its stale expectation for the task completion switch. The selector is 32 × 32 points and the switch is 50 × 32 points at each tested zoom level. An earlier concurrent search run missed focused-card Command-A. An exclusive run on the final source passed all 1,585 search checks, including that path.

The local Direct app is installed in the user’s Applications folder and was reopened. The app and both helpers match the build receipt, and the installed bundle passed strict signature verification. Its version field remains 0.4.107 (168). The source fingerprint distinguishes this revision from the previously uploaded TestFlight binary. [Final suites](final-suites.json) · [Installed app verification](local-install.json)
