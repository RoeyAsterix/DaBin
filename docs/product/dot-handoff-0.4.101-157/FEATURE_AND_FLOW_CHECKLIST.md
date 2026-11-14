# Dot's DaBin learning and flow checklist

Baseline: **0.4.101 (157), candidate 11**, prepared 5 November 2026. This is an **unexecuted observation checklist**, not a new QA pass. Source-backed expected behavior and open qualification items come from the accompanying handoff. Record the version actually observed if it changes.

Use fictional content in an isolated archive or an explicitly approved demo workspace. Useful fixtures: a unique text phrase; a public link; a screenshot with readable words; a two-page PDF; a supported document; an unsupported file; two files with the same name; and three projects with short, long and non-Latin names. Large-archive, destructive, restore and failure-injection exercises require a disposable fixture. Never point them at Roey's working archive.

For every scenario record: **Observed / Failed / Blocked / Not run**, build, hardware/OS, starting state, steps, expected and actual result, evidence, user confusion, recovery and follow-up. Do not mark an item observed simply because source or an older test supports it. A failure discovered during learning needs its own reproducible issue.

## Get oriented and keep control

| ID | Entry / exercise | Expected behavior and learning question |
| --- | --- | --- |
| N01 | Open through menu bar, robot and assigned shortcuts. Tuck away, reopen, then distinguish Quit. | Access stays predictable. Does the user understand hiding versus quitting? |
| N02 | Switch Projects → Tasks → Captions at minimum 400-point width and expanded size. Use a long project name. | Shared header and Search remain stable; project title truncates, controls remain reachable, contextual options change below. Check actual minimum window geometry rather than assuming screenshot pixels equal points. |
| N03 | Focus Search and type, paste, edit, clear and press Escape from each tab and Captions Day/Week. | Input reaches the intended editor. Search remains available and does not silently change the capture destination. |
| N04 | Use Back/Forward, mouse/trackpad navigation if enabled, native Undo/Redo and Command-A in an editor and in a collection. | Navigation preserves expected context; text editing commands take priority when editing. |
| N05 | Select one card, a range and several cards; change scopes and receive a new capture. | Upper-left selection is discoverable. Bulk commands act on the intended frozen selection, not hidden/newly arriving items. Removing the empty count/Select all strip must not remove capabilities. |
| N06 | Navigate with keyboard, inspect focus/tooltips and macOS accessibility settings. | Controls have meaningful labels and visible focus. Reduced motion, contrast and keyboard interaction require actual observation, not an assumed accessibility certification. |

## Save and browse

| ID | Entry / exercise | Expected behavior and learning question |
| --- | --- | --- |
| C01 | Choose a project; manually paste text and a link. Repeat with Auto Capture paused. | Each manual save succeeds and has the right project/receipt date. No account or recording prerequisite. |
| C02 | Import/drop screenshot, PDF, document and unsupported file. | Supported content is recognizable by preview; fallback identifies unsupported files. Preserved copies survive external source removal in a disposable fixture. |
| C03 | Paste/drop through the robot with one and multiple items. | Feedback matches what was saved; no false success or unintended duplicates. Physically verify native input where simulation is unreliable. |
| C04 | Captions Day: browse, filter types, open and return from a detail. | Content remains recognizable, selection reachable and list context understandable. The removed inline idea/task composer does not reappear. |
| C05 | Captions Week: choose trailing dates and 1–7 nonconsecutive past/present dates. | Empty columns hide; each receipt appears once on its stored capture day. Week is not a task deadline calendar. |
| C06 | Change a task's plan, deadline and reminder, then revisit Captions Week. | Receipt identity/date remains unchanged and the task is not copied onto several capture dates. Include timezone/DST fixtures in engineering tests. |
| C07 | Create enough automatic actions in one hour to form a group; expand it. | Four or more successful actions can group; member counts and previews correspond to real saved items. One action may carry several items. |
| C08 | Open media; Fit/Reset, navigate PDF pages, zoom where enabled, close/reopen. | Reading is useful and anchors remain sensible. DOCX selection, physical pinch and reading-position qualification are still open. |
| C09 | Copy and Show original; compare saved link, preserved file and remembered external source location. | Actions open/copy the intended content. Distinguish a managed original, external source folder and preview; do not promise universal source provenance. |

## Record only when intended

| ID | Entry / exercise | Expected behavior and learning question |
| --- | --- | --- |
| A01 | Inspect default Capture settings; enable clipboard monitoring against a known baseline. | Off by default. Only later eligible changes are considered; Record is not microphone/live-screen recording. |
| A02 | Enable screenshot-folder monitoring in a dedicated folder containing an old image, then add a new image. | Independently opt-in; old files establish a baseline, new eligible files can capture. Verify permission and visible status. |
| A03 | Copy outside DaBin, then copy from its card, Search result and text editor while recording. | Eligible external copies save; DaBin's own copies do not recursively create new captures. Explicit manual Paste still works. |
| A04 | Pause/resume each monitoring configuration and inspect the robot's named-project sign. | Actual activity, project destination and visible state agree. The recording sign must not become the focus-timer alarm. |
| A05 | Exercise app exclusions and synthetic sensitive clipboard markers. | Exclusions/checks behave as documented, with honest best-effort limitations. Never use real credentials to test them. |

## Turn material into work

| ID | Entry / exercise | Expected behavior and learning question |
| --- | --- | --- |
| T01 | Create a standalone task using +, then convert an existing screenshot and PDF into tasks. | Original media, identity and receipt facts remain. Titles describe the work instead of leading with “pasted image”. |
| T02 | Open a created task and edit title/content, comment and reminder. | One outer reading scroll; content first, Comments/Reminder/Plan & steps below. No section-selector dropdown. Edits persist across navigation. |
| T03 | Use the bottom-right fullscreen button on an image/PDF attachment; return. | Task preview itself stays passive during scrolling. Fullscreen preserves task context; this button is specific to images/PDFs. |
| T04 | Plan Today/Tomorrow/Unplanned, set time, priority and a separate deadline. | These modify their own fields; original capture date and unrelated reminder do not change. Observe Today, Upcoming and Needs another look behavior. |
| T05 | Add/edit/check a checklist; inspect daily/weekdays/weekly/monthly recurrence. | State survives reopen. Observe exact recurrence behavior before promising it; test completion and next occurrence without confusing receipts with scheduling. |
| T06 | Save/reschedule/cancel a reminder; test denied and allowed notification permission. | Permission is requested in context; reminders accurately reflect saved state and do not duplicate after relaunch. Denial remains understandable. |
| T07 | Start/pause/end a short focus session and let it finish. | Timer feedback is separate from recording and reminder state. Finishing a timer does not automatically complete the task. |
| T08 | Complete, locate under Completed and reopen a task. | Completion state is clear, media/checklist preserved, and section membership does not duplicate the same task. |
| T09 | Look for weekly deadlines within Tasks and document the gap. | **Requested capability, not exposed in build 157.** Today/Upcoming/Completed are current; Captions Week is not a substitute. Research the desired planning model before implementing. |

## Projects, snippets and Shelf

| ID | Entry / exercise | Expected behavior and learning question |
| --- | --- | --- |
| P01 | Project selector → New project; then Manage projects below it. | Create and manage in DaBin. Long names stay usable; selection and capture destination remain clear. |
| P02 | Projects → Explorer; switch All/Files/Captures & notes/Links/Tasks. | Filters retain original content semantics. An image task can remain an image while also being a task. |
| P03 | Projects → Clipboard → Recent/Snippets. Save, rename, copy and remove a snippet alias. | Named text/link snippets reference saved items. Removing an alias does not imply deleting the original. Not system text expansion. |
| P04 | Combine project/date/type/origin/source filters and clear them. | Empty results explain the effective scope; clearing filters reliably returns expected content. |
| P05 | Add existing captures to Shelf; paste/drop/import new content; remove membership. | Shelf references remain correct. Removing membership keeps the underlying capture. |
| P06 | Export Shelf while a filter hides part of the project collection. | ZIP scope is the selected project's entire Shelf; files/text are usable, duplicate names safe and external originals untouched. Is this scope clear to a user? |
| P07 | Rename and archive a project with unfinished tasks/drafts; restore it. | No artificial draft prerequisite. Archived content remains searchable; restored state is coherent. Archived notes require restoration to edit. |
| P08 | Move all contents into an existing active destination with its own note. | Captures, tasks, attachments and applicable notes move/merge; source remains empty. Inspect every content type and failure recovery. |
| P09 | Remove a disposable project without deleting contents. | Work moves to Unfiled. Distinguish this from Move all, Archive and Delete project and contents. |
| P10 | Delete a disposable project and contents; recover through Recently Deleted. | Captures/tasks/notes are recoverable; external originals remain. Independently archived children and inherited project archive state are not conflated. |

## Rich project notes

| ID | Entry / exercise | Expected behavior and learning question |
| --- | --- | --- |
| O01 | Projects → Notes for two projects and Unfiled. Format title/headings/body, lists, checklist, colors, links and alignment. | Separate rich documents persist, editor responds naturally and formatting is discoverable. Notebook Checklist inserts `☐` text; it is not task-style checkbox state. This is a document, not an infinite canvas. |
| O02 | Add inline image/file and insert a small drawing. | Attachments remain visible and editable as supported. Explain bounded image/attachment limits without losing existing content. |
| O03 | Find in note; Undo/Redo; leave/reopen; quit/relaunch in a fixture. | Authored text, selection/focus expectations and autosave remain reliable. Do not confuse Find in note with global Search. |
| O04 | In an isolated test, trigger a failed/oversize save, then retry. | Not-saved status is visible and rich draft remains recoverable; the app must not silently truncate or discard it. |
| O05 | Save note, Make task, export editable RTFD, inspect PDF copy. | Save note creates a visual PDF capture while the editable notebook remains. Task copy and exports preserve intended attachments; RTFD is editable. |
| O06 | Delete disposable notes and restore. | Recovery preserves rich content; archive restriction and deletion are distinct. |

## Search and local indexing

| ID | Entry / exercise | Expected behavior and learning question |
| --- | --- | --- |
| S01 | Search unique saved phrases, snippet aliases and project notes from every primary tab. | Correct saved content is found; no claim of searching the whole Mac or semantic AI. Check context before/after returning from a result. |
| S02 | Search locally recognized words inside supported image/PDF/document fixtures. Inspect pending/failed indexing and retry/copy recognized text. | Results agree with actually recognized content. Unsupported/partial text is explained; no invented extraction success. |
| S03 | Refine by project/type/source and All dates/One day/One week/Date range; include archived items and non-Latin text. | Exact IDs match expectations; notes use their update-date semantics. Clearing refinements restores scope. |
| S04 | Use large and long-text archives with exact expected result sets. | Measure cold/cached model stages separately from native typing/presentation; Unicode and normalization optimizations must preserve hits. Hardware qualification remains pending. |

## Reuse, recover and configure

| ID | Entry / exercise | Expected behavior and learning question |
| --- | --- | --- |
| R01 | Multi-select mixed content; Copy, Export ZIP, Archive/Restore and Delete. | All applicable operations remain available; destination scope is explicit and unintended hidden items do not join the action. |
| R02 | Physically drag Text, Link, File and multiple items to real external receivers. | Receiver gets correct contents; no accidental preview activation. Current corrected-build physical acceptance is still unverified. Record receiver, signed build and exact payload. |
| R03 | Export and manage → Copy/Export Day or Week; compare project ZIP and selection ZIP. | Day/week export is plain text; other exports have their own scope and content. No export is mislabeled a complete backup. |
| R04 | Back up a disposable archive, restore missing/identical items, then exercise a conflict. | Checksums validate, identical records are preserved, conflicts stop safely. Do not overwrite the real archive or assume app preferences/file grants are included. |
| R05 | Inspect Recently Deleted; restore and separately test permanent deletion on disposable data. | Recoverable and irreversible actions are distinct. Original external files remain untouched. |
| R06 | Storage → clipboard cleanup Never/7/30/90 days and Clear unfiled copies. | Eligible inactive automatic copies move to recoverable trash; tasks/reminders/project resources/pinned/snippet/Shelf items are protected. |
| R07 | Settings → Capture/Buddy/Appearance/Access/Storage/Privacy; run tutorial. | Controls are findable, current settings are legible, privacy/support language matches actual behavior. |
| R08 | Disable Enable zoom; test separate workspace zoom/resize controls and normal scrolling. | Magnification can be disabled while Fit, page navigation and ordinary scroll remain useful. Expanded size and task reading stay coherent. |
| R09 | Test Corners, Camera island and Both, preferred external corner, quiet mode and reduced motion. | Both reveals at the approached location rather than duplicating robots. No-island displays fall back to a corner. Double-clicking the open head tucks the workspace away. |
| R10 | Toggle optional website previews with fictional manual/automatic links. | Default off; enabled requests apply to manually saved links. Automatic links are not fetched. `.ai` file support means Adobe Illustrator, not AI processing. |

## Durability and resource qualification — separate engineering sessions

| ID | Exercise | Evidence required |
| --- | --- | --- |
| Q01 | Actual signed app on another Mac; launch, search, external-file permissions and core journeys. | Build identity, hardware/OS, signing/distribution channel, physical results and preserved data. TestFlight availability alone does not prove this. |
| Q02 | Move between displays; hotplug; Spaces; sleep/wake; reopen while recording or timing. | No crash/data loss, correct robot/window location, usable focus, monitoring/reminder state and recovery. Prior whole-app quits are historical regression targets. |
| Q03 | Interrupted save/import/project move/backup and low-space/write-failure fixtures. | Explicit failure state, retained drafts/journals, no silent overwrite, no resurrection of deleted records; source originals intact. |
| Q04 | Fixed 5k/10k archives, 12 view cycles, large documents and 75 MP image; stable thermal conditions. | Exact workload and all samples; foreground readiness versus maintenance drain; peak/settled RSS and footprint; correct results and reading anchors. Final qualification is pending. |
| Q05 | Unchanged 600-second workspace/document zoom gate. | Input→layout p95 ≤ 50 ms and steady runloop p95 ≤ 33 ms. Preserve the recorded misses; do not round/retry-to-pass. |
| Q06 | M1 Air 8 GiB/macOS 14 reference: product launch, hidden idle and paired battery method. | Use the handoff's scoped budgets. Test Auto Capture off and enabled states separately. A faster development host cannot establish reference-host acceptance. |

After the learning pass, return a small evidence-backed backlog and one bounded improvement proposal. Keep usability observations, confirmed defects, historical regressions, missing requested capability and unverified qualification separate. Do not certify that the app is bug-free.
