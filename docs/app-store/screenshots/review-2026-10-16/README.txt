DaBin native App Store screenshots — 16 October 2026
Version 0.4.81 (137)

Eight English screenshots, each 2560 × 1600 pixels, PNG, opaque RGB.
Suggested upload order is the numeric filename order:
01 Capture — capture inbox with permanent global Search and fictional previews.
02 Projects — preview cards in the fictional Coastal studio project.
03 Tasks — the actual Today planning view, with an image task and deadline.
04 Week — the Captions weekly receipt browser, including permanent search.
05 Select — selected project cards with actual multi-item actions.
06 Search — the actual global search field, results and preview.
07 Notes — the native project notebook, formatting toolbar and embedded sketch.
08 Expanded — the actual larger image view and zoom controls.

All records are mock data created for these screenshots. Coastal studio,
Weekend ideas, text, task plans, filenames, drawings, landscapes and the PDF
brief are fictional/self-authored. No personal captures, private documents,
real names, third-party websites, brands or stock photography are included.
The DaBin robot is the canonical production artwork already shipped in the
app; ownership confirmation for all shipped brand assets remains part of the
submission rights checklist.

Actual current production SwiftUI/AppKit views are rendered into isolated,
non-key offscreen windows at 2×. The headline, subtitle and opaque pale
background are marketing composition outside the app window. App controls,
text, previews and layout are native; none are drawn over or replaced. The
Capture and Tasks views use the actual 75% workspace zoom option. The Capture and Tasks
shots use taller native windows, with marketing copy beside them, so the
complete first image card and its metadata fit. Capture shows its normal empty
composer, permanent Search, date and project control; Tasks retains its title
and deadline. Expanded View
uses its standard native macOS titlebar; that native window snapshot is placed
on the marketing background at its original point/pixel size.
PNG conversion removes the already-opaque alpha channel; it does not resize,
sharpen, composite over, or repaint the native app content.

Privacy controls: temporary isolated archive and preferences, disabled web
previews/automatic capture, injected notification/clipboard boundaries, no
permission request, no notification delivery, no general clipboard access,
no native app activation, no global keyboard/mouse input, no installed-app
control. Temporary fixture storage is removed on exit.

Reproduction (coordinate with native focus/performance QA first):
  <Python with Pillow> docs/app-store/screenshots/review-2026-10-16/export_screenshots.py --render

Use the bundled Python runtime returned by load_workspace_dependencies, or
a local Python installation with Pillow.

The fictional fixture seeds originals and CaptureRepository metadata in one
transaction, then loads actual CaptureStore. It avoids repeating archive
maintenance for each mock card and is not a persistence/performance test.

The exporter requires a current, hash-verified Release DaBinTestCore module,
compares production inputs before and after export, records the chosen
module distribution and receipt, verifies image dimensions/nonblank content,
checks alpha is fully opaque, and writes manifest.json plus native-renders.json.
The version guard prevents silently presenting these as a different build.
No historical screenshot set is replaced by this tool.

These are listing assets prepared from the current source. Before submission,
compare all views with the exact distribution-signed sandbox build selected
in App Store Connect. This parity check, the signed archive/upload, App Store
Connect account fields and Apple's review are separate release gates. A
native screenshot render does not establish that those gates have passed.

Apple screenshot specifications:
https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/
Apple upload guidance (1–10 screenshots, supported image formats):
https://developer.apple.com/help/app-store-connect/manage-app-information/upload-app-previews-and-screenshots/

No pricing, free, advertisements, in-app-purchase or unimplemented-feature
claims are printed in the screenshot graphics. Pricing is configured in
App Store Connect and the submission metadata.

Rejected build 136 drafts are preserved under drafts-136-before-final-review/
and must not be uploaded. The final build 137 source/module hashes are recorded
in manifest.json after the coordinated final render, including the strict rich-note
PDF export, ImageIO attachment validation and cumulative rich-note file-batch byte
preflight changes, plus permanent global Search on Captions/Inbox. Every final PNG
was reinspected against that final current core. The accepted pre-Inbox-search set
is preserved under prior-core-before-inbox-search/ as evidence, not upload assets.
The wide Capture review set is likewise preserved in
wide-capture-before-final-composition/ and must not be uploaded.
