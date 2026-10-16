Large-media diagnostic for current DaBin 0.4.68 (123)
Prepared 2026-10-12. No production or frozen QA files changed.

STATUS
Python AST, the 17-case plan, and exact module/source/binary binding passed offline.
Swift compilation and native execution have NOT been attempted. Wait for the root
agent to grant the serial native execution slot after the full 134-suite run.

FILES
LargeMediaProbe.swift — external @testable fixture, AppKit delegate with default
failure, full completion marker, image/PDF/document helpers, own-process counters.
run_diagnostic.py — exact source/binary receipts; isolated cases, output/marker/
completion validation; artifact/source immutability; only a plan without --run.
plan.json — planned 17 cases, not execution evidence.

RUN AFTER THE SERIAL SLOT IS GRANTED
From <local-workspace>/complete-local-qa-2026-10-12:

  python3 -B large-media-diagnostic/run_diagnostic.py \
    --module-dir working/native/build/qa-cache/direct-fa0e672c49fe5f79aa693e9c0c9376012a437fbaaebedfa7326a68fb5940bd4c \
    --output large-media-diagnostic/run-baseline-123 --run

The current module path above is source-bound by module-ready.json. A stale module
fails before compilation. Every output directory must be new. No historical KARI
or canceled optimization module is imported. --only can select case IDs shown by
plan.json for a short initial compile/run; omitted cases remain explicitly absent.
Keep the first failed report/log intact and use a new output path on retry.

WORKLOAD AND SAFETY
- A separate unmeasured process creates 10000x7500 PNG/JPEG fixtures (75 megapixels,
  a 300MB generator raster), four 1000px corner markers, and centered 4px stripes.
- The PDF contains 20 vector/text pages alternating portrait and landscape.
- DOCX and RTF contain 150 synthetic paragraphs. No external documents are opened.
- Six direct decode cases at 600/1600/8192, six image canvas cases at380/760/1200,
  four PDF/DOCX cases at380/1200, and one RTF760 case. Each has a fresh process.
- Each preview copies the generated fixture into a unique owned temporary archive
  under its output directory and removes that archive after use. Persistent user
  preferences, live capture store, clipboard, notifications, shell/Finder opening,
  network, global input, and installed-app state are not used.
- Own borderless offscreen windows receive synthetic native image mouse/gesture
  events. PDF and document controls use their actual zoom state/native views.
- Fixture originals and current module/source/harness hashes are checked again.
- Compilation and generation failures are explicit. A zero native exit is not
  enough: complete report, positive checks, passed flag, exact completion marker,
  original hashes, and source identity are all required.

MEASUREMENTS AND LIMITS
20ms own-process physical footprint and resident memory; start, peak, settled per
phase; the OS process RSS high-water counter is also retained. Generation is in a
separate process. Preview baseline starts after isolated storage setup and copy.
Decode time and view-load time are distinct. The latter is observed model/native
view readiness, not display-presented latency. Renders are separately labeled
fidelity phases because taking a bitmap changes memory usage. Lower-level memory
scalars are sampling evidence, not new acceptance budgets or a lowest-Mac claim.

In-view measurement phases cover load, fit, native100, pinch, fit again, unmount
and a settled wait. Decode cases cover allocation, held decoded image, fidelity,
release and settle. The source cache is intentionally left as implemented.

WindowServer, GPU, Quick Look helper process memory, battery energy, display
refresh latency, and physical trackpad behavior are NOT included. Quick Look's
native subservice pixels may not appear in cacheDisplay snapshots. Inspect all
PDF/DOCX/RTF PNGs before asserting visual correctness; the harness reports manual
visual verification pending even when automated assertions pass. A blank document
render cannot be turned into proof by its correct preview URL and frame alone.

FIDELITY / BEHAVIOR CHECKS
- Requested decode bounds and source aspect ratio.
- All four equal colored corners visible with comparable area in initial Fit.
- Native100 fine center stripes remain resolvable in a native-resolution crop.
- Native double-click 100%, native magnify, native drag, then centered Fit again.
- PDF retains 20 pages and vector text, uses full media box, reaches page two,
  and native PDFKit scale follows zoom state. PDF fit markers must remain visible.
- Quick Look uses precisely the generated managed URL and grows its native preview
  frame when zooming. DOCX/RTF pixels require the manual step described above.
- Current native100ContentIsSourcePixels is recorded explicitly: current8192 decode
  cannot represent a10000px source at true full-source100%. That is a known semantic
  limitation, not silently treated as full-source fidelity by this diagnostic.

READ-ONLY SOURCE FINDINGS / SMALLEST CHANGE CANDIDATE
CaptureExtendedCanvas.swift: ExtendedCaptureImage currently requests8192 pixels
on mount regardless of viewport. CapturePreviews.swift owns a32MiB NSCache, but
an individual8192x6144 RGBA bitmap costs192MiB and the visible NSImage retains it.
The cap limits cache retention only; it does not bound decoder transient memory
or the visible surface. PNG and JPEG must be measured separately because decoder
subsampling and transient allocation behavior differ.

CaptureZoomState.fittedScale also clamps to minimumScale0.05. The current8192px
logical image cannot fit in any viewport narrower than409.6pt. The380px marker
case should expose cropping independently of memory. Keep that failure visible.

If measurement confirms expensive Fit allocation, the narrow implementation is:
1. Read inexpensive oriented dimensions separately from decoding so reducing
   resolution cannot alter logical image extent, zoom percent, or pointer/pan.
2. Decode Fit to the visible image extent times the window backing scale; retain
   the old rendered image while a larger, cancelable request is in flight.
3. Increase resolution only as zoom demands it, using a few stable pixel-size
   buckets and a short debounce. Preserve the existing maximum until a separate
   true-source100% decision is made. Don't recreate the image for every gesture.
4. Permit Fit below5% for large originals, while retaining intentional bounds for
   interactive zoom. Add narrow wide-image/viewport regression coverage.
5. Verify same geometry, corner pixels, zoom anchor, pan, cancellation, and image
   switching on both PNG/JPEG before considering a changed production module.
No change is implemented or performance saving claimed yet. Region tiling would
be a larger redesign; these measurements should justify whether it is necessary.
