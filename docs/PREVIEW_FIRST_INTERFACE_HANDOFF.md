# DaBin preview first interface handoff

Design refinement for implementation · 16 October 2026

The captured content is the main event in DaBin. Every card should lead with the creative, document, captured text or task content—not its filename. Opening an item should immediately reveal that content in an interactive in-app preview, with navigation and management controls taking a supporting role.

This applies across Captions, Day, Week, Projects, search results and task cards. It extends the [navigation and adaptive zoom handoff](NAVIGATION_AND_ZOOM_HANDOFF.md); where that earlier brief prohibits preview-driven window resizing, the zoom behavior below takes precedence.

## Cards lead with content

Use the same reading order everywhere: **content preview → short content label if needed → compact metadata and actions**. A small project or type indicator may sit beside the preview, but must not become another full header above it.

Make the preview the largest region of a media card; aim for roughly two-thirds of its area at the standard layout. Do not enforce that ratio by adding empty space to a short text item. Preserve image proportions and enough of the original composition to recognize the creative. Compact layouts may reduce the preview, but must not replace available content with a filename-only row or a task icon.

| Item | Primary card content |
| --- | --- |
| Image or creative | Actual image, large enough to recognize without opening it. |
| PDF or supported document | A rendered page or meaningful local content excerpt, not a large file-type icon. |
| Captured text or note | The actual opening text, with readable typography and original line breaks where practical. |
| Task with source content | The associated creative/text preview, with a small completion control and task label. |
| Task without source content | Its user-written task title, description or checklist. A task title is meaningful content; an attachment filename is not. |
| Video or link | A representative video frame or available link preview/text; no automatic playback or new remote fetch solely for layout. |

For a task with multiple attachments, show a primary attachment plus a compact count/thumbnail strip. Never silently discard access to the others. Keep task, note and caption types distinguishable through restrained labels and controls, not competing banners.

Filenames belong in muted, secondary metadata: one truncated line where useful, with the full name available through accessible details and optional tooltips. Do not repeat a filename as both a large heading and a label. Keep project context, captured date/time and type readable in a compact footer; retain the existing date/time-before-type ordering.

Keep only the most-used card actions immediately visible: selection when needed, task completion where applicable, and one overflow menu. Secondary actions such as rename, export, source details and opening externally belong in that menu. Controls must remain keyboard-accessible and discoverable, not hover-only.

## Opening an item reveals the preview

An unmodified click on a non-control area of a card, its content label or its preview opens the item's in-app content page. Selection controls, task checkboxes, overflow buttons, native preview controls, Command/Shift selection clicks and completed drags perform only their own action; they must not also open the item. The first fold—the area visible before scrolling—must show the creative or captured text. Do not land on a filename header, task-planning form, comments, metadata or a closed Preview tab.

- Start with a compact navigation/context bar, followed immediately by the open preview. Allocate most of the remaining viewport to content.
- Keep the preview as the main pane. Put comments, scheduling, task controls and file information in an adjacent inspector on wide windows or below the preview on narrow windows. They must not replace the preview through mutually exclusive content tabs.
- A task follows the same rule: its source creative/text opens first; a text-only task presents its title, description and checklist as the primary content. Timing and scheduling remain secondary.
- Show complete, selectable captured text in the detail reading view. Long text can scroll or be rendered incrementally; it must not require “Open Extended View” merely to read beyond a short excerpt.
- Keep “Open in default app” as an explicit secondary action. Opening an ordinary card must not unexpectedly leave DaBin. External links within the content still open when deliberately activated.
- Fresh card opens start at the preview, regardless of the previously selected management section. Back/Forward may restore the user's reading position and per-item preview zoom; global workspace zoom does not rewind with history. Explicit edit/comment/reminder actions may focus their controls without unmounting the preview.

Loading and unavailable previews keep the content area in place: show progress, then the real content; on failure show a concise explanation, Retry when possible, and an explicit open-file action. Never present an invented preview, blank expanse or indefinite spinner as successful loading.

## Zoom keeps the content central

The open preview supports in-app zoom immediately, without another expansion click. Start a newly opened media item fitted to its preview area. Provide pinch, supported mouse zoom, keyboard commands and a compact set of visible controls: Zoom Out, percentage, Zoom In and Fit. Text zoom changes readable text size and reflows lines; it does not scale a screenshot of the text.

Use the existing distinction between **preview zoom** and **workspace zoom**. A gesture over the preview changes its content scale, not every toolbar and label. Workspace zoom applies to the surrounding card layout. Never apply both scale factors from one gesture.

When “Resize window with workspace zoom” is enabled, extend that preference to preview zoom and rename it **Resize window with zoom** so its scope is clear. A floating window may grow as its preview is enlarged and shrink as zoom is reduced, within screen and minimum-size limits. This is a request from the preview's zoom owner to the window controller—not a second workspace-zoom gesture. With the preference off, zoom only inside the current window. Expanded/full-screen windows retain their frame.

Keep the zoomed point, selection and reading position stable while the layout responds. The preview gains the space; metadata, filename headings and icon rows must not grow until they displace it. At a screen boundary, continue content zoom with appropriate pan/scroll. Fit returns to a readable fitted preview and restores any temporary preview-driven expansion, unless the user explicitly resized the window afterward.

Preserve the existing geometry and gesture lifecycle rather than creating a competing resize system. Do not reset zoom on a preview refresh, rebuild all cards on every gesture tick, or synchronously load every original file. Keep list virtualization, bounded preview work and the robot's normal geometry and open/close behavior.

## The logo returns to Captions

Every DaBin logo used in app navigation goes to the same destination as the existing **Captions** navigation button. It must not open Projects or toggle the current view. In current source that destination is `openInbox()`; Day and Week remain separate views, so do not substitute `openDaily()` or silently reset to today.

Keep the logo available on Projects alongside the compact project chooser, rather than replacing it with that chooser. Its accessible label and help text should say “Go to Captions.” Preserve drafts and existing navigation safety checks; do not discard edits to force navigation. This changes the navigation logo, not the robot island's open/close interaction.

## Remove redundant All controls

Remove the standalone **All** content-type icon/chip from the capture and project filter controls. No active type filter means all item types in the current scope. Selecting a type activates it; selecting it again or using its clear control removes it. Expose the selected state and “Clear type filter” action to keyboard and assistive-technology users.

Do not remove the underlying unfiltered model state. Clearing a type filter must retain the current project, query, day/week and source filters. Do not remove unrelated scope choices such as “All projects” or “All dates,” or confuse them with Unfiled. Avoid a permanent “Clear” control when nothing is filtered.

## Compact Day and Week controls

Use one shared compact toolbar for date navigation, date/range selection and the Day/Week switch. Keep history arrows visually distinct from previous/next-date arrows. Preserve custom selections of up to seven days, their Apply/Cancel behavior, and access to Today.

Consolidate repeated icon rows and move secondary actions into one overflow menu. Keep search and active-filter state discoverable. At normal widths, use one row for timeline controls; at narrow widths, prioritize essential controls and use overflow or a compact second row instead of shrinking hit targets. Do not duplicate the selected date or project name across stacked headings.

Weekly column dates and counts remain useful content labels, with their existing open-day action. They should be compact, not removed as though they were redundant toolbar controls. Preserve quick-capture drafts, date selection, scroll and filter state while changing views. The recovered vertical space goes to previews, not larger branding or decorative padding.

## Implementation map

| Area | Starting points and required adjustment |
| --- | --- |
| Card hierarchy | [CaptureCards.swift](../native/Sources/DaBin/CaptureCards.swift), [ProjectWorkspaceCard.swift](../native/Sources/DaBin/ProjectWorkspaceCard.swift), [WorkspaceItemCard.swift](../native/Sources/DaBin/WorkspaceItemCard.swift), [SearchResultCard.swift](../native/Sources/DaBin/SearchResultCard.swift). Make preview/content first across normal and compact layouts, including task fallbacks. Check grouped/hourly cards for the same hierarchy. |
| Detail landing | [DetailScreen.swift](../native/Sources/DaBin/DetailScreen.swift). `restoreSection()` currently defaults tasks to `.task`; mutually exclusive panes and the title-first header conflict with this brief. Preserve existing drafts, focus and save controls while changing the hierarchy. |
| Preview and resize | [CaptureExtendedCanvas.swift](../native/Sources/DaBin/CaptureExtendedCanvas.swift), [CornerController.swift](../native/Sources/DaBin/CornerController.swift), [WorkspaceZoom.swift](../native/Sources/DaBin/WorkspaceZoom.swift). Current detail code already connects media zoom through `onCaptureMediaZoom`; refine that path, verify the shared preference and avoid duplicate resize ownership. |
| Logo and timeline | [BoardView.swift](../native/Sources/DaBin/BoardView.swift). The logo currently calls `openLibrary()` and is replaced on Projects; change routing, accessibility identifiers and conditional placement. Refine shared `timelineControls` rather than building separate Day/Week toolbars. |
| Type filters | [CaptureFilterStrip.swift](../native/Sources/DaBin/CaptureFilterStrip.swift), `BoardView.tabFiltersMenu`, and [project filter state](../native/Sources/DaBin/Interface/Workspace/ProjectWorkspaceContent.swift). Remove the redundant visible All control while preserving reset semantics and scope. |

## Acceptance checks

1. Across Captions, Day, Week, Projects and search, image/PDF/text/task cards lead with real content. Long filenames cannot push it below the card header. Tasks without images still show meaningful text, not only a task icon.
2. Opening each content type shows its preview or actual text before scrolling, at normal and narrow window sizes. A previous visit to Comments or Task settings does not change a fresh card's landing view.
3. Preview remains present when working with task controls or comments. Text selection, editing, task completion, drag/reorder and keyboard navigation still work.
4. Pinch, mouse and keyboard zoom have one owner. Test floating, expanded, coupling-off, screen-edge and manual-resize cases; Fit restores correctly without frame drift or lost selection.
5. Clicking the logo from every app route reaches the existing Captions destination safely. Projects retains both the logo and its chooser; drafts and the robot's open/close behavior are preserved.
6. No redundant All type chip remains. Clearing the selected type restores all types without altering project, words, date range or source. Independent search-scope resets still work.
7. Day/Week controls use less vertical space without hiding dates, active filters, history/date distinctions or essential actions. Test narrow windows, custom week selections and increased workspace zoom.
8. Verify loading, unsupported files, failed previews, long text, multiple task attachments, tooltips-off, VoiceOver and Reduce Motion. Profile zoom and navigation with auto-capture active using isolated fictional data; keep live captures, private files and existing capture-exclusion protections untouched.

Deliver implementation and device-test evidence separately from installation or release status. This handoff does not request a local installation, push or App Store submission.
