# DaBin usability and durability QA

November 14–15, 2026 · DaBin 0.4.108 (180) · Apple Silicon MacBook Pro, macOS 27.0.1

The installed local release passed **166 of 167** registered native suites. The outstanding suite measures steady zoom timing under sustained load. The ledger checks each test against the installed production-source and fixture hashes and retains earlier failed attempts. [Native test ledger](native-results.json)

## Reproduced and corrected

| What a user could encounter | Correction and evidence |
| --- | --- |
| An archived task appeared in **Attach to Task** and accepted new files through an already-open picker or drop. | Both pickers and the storage write now exclude archived tasks and tasks in archived projects. Restoring the task or project makes it available again. Existing attachments survive. The two menus now share one list of eligible tasks and reuse the archive membership indexes. |
| A preview metadata write could fail after the card had already changed its title or preview status. | Generated previews now retain the last saved metadata on failure and can be retried. A rejected write and successful retry are covered by regression tests. |
| Selecting an unavailable replacement reMarkable folder could disconnect the working folder. | DaBin validates the new bookmark and folder before replacing the current connection. The old folder still imports new fictional notebooks after a rejected replacement. |
| Pinning a search result forced DaBin to scan the archive again. | Search now tracks changes to snippets and notes separately. In a paired Release test with 5,000 captures, all 295 matches remained correct through 30 pin and unpin operations. Median time reading the cached results after each operation fell from 29.857 ms to 0.004875 ms. The timed interval excludes saving and rendering. |
| At 380 points wide, the search prompt clipped mid-word. One match on one date appeared as “1 matches · 1 dates.” | The visible prompt now reads **Search DaBin** and retains its full accessibility name. On all seven tested routes it needed 76 points of a 167-point field. The old prompt needed 189 points. Result and date counts now handle singular, plural and zero independently. |

## Native interaction checks

On the corrected local Release build, the header passed 5,271 native checks, the workspace passed 971, and the image/PDF reader passed 188. The header fixture now filters for its intended project before choosing it, just as a user can in a long list. The reader checks included reopening, programmatic movement across two attached displays, closing with Escape and closing with Command-W. The final build passed 1,575 checks for the permanent search field, including typing and private paste from Projects, Tasks, Captions, Day and Week. The earlier two-display run passed 1,585, including keyboard input after moving between displays. The separate preview gesture suite passed 354 checks against the actual mounted view, including cropped or resized images and points outside the preview.

The WindowServer drag test transferred text, a link, a file and a mixed selection both individually and consecutively in one window. All eight drops saved their exact contents, survived reopening and left their sources intact. One earlier synthetic link drag ended before macOS delivered it to the receiver. The instrumented runs did not repeat that failure. [Native drag receipts](native-drag-summary.json)

Opening Manage Projects a second time could leave its search field ignoring the first Escape. A trace on the real workspace panel showed the closing project picker still owned a keyboard handler and consumed the key. Menu keyboard handlers now check whether the form is still presented, including its specific opening for inline menus. After the fix, two independently launched Release runs passed all 329 checks each. The final build with the zoom changes passed the same 329-check suite again. Each opened management twice in one Tasks window, sent one queued Escape each time and verified that the same project and route stayed visible. [Project-management receipts](project-management-escape.json)

The zoom layout test initially timed out closing a native More menu while another suite used the foreground. Repeating the same test by itself passed all 1,329 checks, including the menu and pointer anchors at 75%, 100%, 150% and 200% scale.

At 380 points, the search prompt remains legible in Settings and a one-match search uses the singular count. [Settings screenshot](compact-settings.png) · [Search screenshot](compact-search.png)

The corrected code also passed eleven App Store configuration suites, including native search typing, plus both hosted XCTest cases. A two-launch, ad-hoc-signed App Sandbox fixture passed 31 checks covering saving, reopening, exports, and access restrictions. Four prerecorded English fixtures were tested offline with the installed speech helper. The expected transcript text matched in each case, including silence. The two-speaker recording retained separate speaker labels. [Additional checks](additional-checks.json)

## Workspace zoom under load

The first ten-minute run started with 5,000 records and committed 399 new captures. Its 95th-percentile input-to-layout time was 29.31 ms against a 50 ms limit. The steady-zoom run-loop interval reached 34.95 ms at the 95th percentile, exceeding the 33 ms limit. During the separate 100-capture burst, the longest interval was 211 ms. Resident memory rose from 208.5 to 222.5 MiB while the synthetic archive grew. [Initial timing measurements](performance-before-menu-and-zoom-fixes.json)

Profiling during native window resizes showed repeated ideal-width measurements of the same project cards. The Bubble card layout now reuses its measured width within each SwiftUI layout revision. Opening a project with no active filter also uses its cached items directly. Previously it recalculated date strings for every item when the list changed, even when no date filter applied.

On the next full run, input-to-layout p95 improved to 25.48 ms. The steady run-loop interval improved to 34.54 ms and still missed 33 ms. The longest interval fell from 211 to 178 ms. The shorter passing run did not satisfy the ten-minute gate. [Second full run](performance-after-card-cache.json)

Four further changes were measured in isolated builds: reducing intermediate font adjustments, combining native host layout calls, simplifying the padding click target and separating grid geometry updates. None improved end-to-end response over the installed build in the comparison. The installed build keeps the measured card and project-filter changes. [Profiling and comparison results](zoom-profile.json)

## Archive and restart coverage

The storage stress test passed 8,586 assertions with 1,000 seeded records, 320 mixed operations, 19 injected write failures, 25 restarts and four process kills during import and deletion. After each forced exit, the test reopened the same fixture and checked recovery. It also restored a 1,008-record backup. A separate draft suite killed and reopened seven UI fixture processes, and the flow stress suite passed 11,674 checks across all 12 workspace routes. All archives used for this test were synthetic. [Durability measurements](durability-stress-report.json)

## Accessibility test correction

On this Mac, a SwiftUI button can perform its action while Apple's external accessibility API returns a generic failure. The previous test reported a broken Comments button even when its editor opened. The revised test checks the button is enabled, sends one press and verifies the actual state change. A negative control that withheld the press still failed. Spoken VoiceOver navigation requires its own human check.

## Installed build

The verified local package was installed in `~/Applications/DaBin.app` after a normal quit, and the new process finished launching. The previous app bundle was backed up. Over one minute without scripted input to that process, DaBin averaged 0.52% of one CPU core, with median resident memory of 135.84 MiB and a peak of 135.92 MiB. This measures one post-launch minute on this Mac with the existing settings. [Installation and resource sample](installed-local.json)

## Qualification limits

The tests ran on one Apple Silicon Mac. The first campaign exercised two attached displays. That run completed 24 native mixed-scale drags and 11,795 checks. When the final campaign reported one display, it completed 445 local rendering checks and explicitly skipped the hardware-dependent drags. [Display coverage](display-coverage.json) The drag driver used macOS WindowServer events. The transcription checks used prerecorded audio, and the reMarkable tests used local notebook fixtures. This run leaves macOS 14 on the minimum-spec Mac, battery use, physical sleep/wake, actual notification delivery, live Mac audio plus microphone capture, physical tablet sync, trackpad feel and spoken VoiceOver navigation unverified. After extracting the ZIP, all 30 files matched the local build byte for byte. The extracted app passed strict verification of its ad-hoc code signature.

## Follow-up checks

- Run the same ten-minute zoom workload and the battery protocol on the 8 GiB M1 MacBook Air reference. Record the phases where the interval exceeds 33 ms alongside a physical trackpad session so the timer readings can be compared with visible stutter. [Performance reference and procedures](../full-local-qa-2026-10-15/harness/performance-harness/README.txt)
- On that Mac, keep the same Tasks project open, enter and leave Manage Projects twice, then resume a search by keyboard. This short workflow checks the handoff between the project picker, search editor and board that exposed the original Escape bug.
- Test a real two-person meeting with Mac audio and the microphone, and import a notebook from a physical reMarkable. The offline audio and notebook fixtures provide reproducible checks for the processing and storage steps.

## Search diagnostics

A remaining AppKit warning occurs when a SwiftUI result list changes its rows. Deferring DaBin's own row measurement keeps that work out of its bounds callback. The warning still reproduces in a standalone SwiftUI list with no DaBin code. The production and standalone warning traces share the same 36 native frames. Keep the reproducer alongside future macOS compatibility checks. [Reproducer and measurements](search-diagnostic/README.md)
