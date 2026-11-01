# DaBin 0.4.86 (142)

Zoom interaction corrections, retaining the robot placement changes in build 141.

- Pinch movement uses a stable starting scale, so reversing direction responds immediately and equal opposing movements restore the starting size.
- Empty gesture events preserve Fit. A real final pinch movement is applied before the gesture ends.
- Compact windows grow smoothly from their existing size; continuous zoom lets AppKit combine drawing with its next display pass.
- Preview expansion continues to provide more space for images and documents. Quick Look avoids multiplying document growth by window growth.
- Active preview zoom keeps its original input owner when the pointer crosses the preview edge.
- Scrolling immediately after zoom cancels delayed position corrections. Expand/Restore and dragging preserve a compact zoomed window.

Validation and delivery status: [current QA report](qa/zoom-naturalness-2026-10-27/REPORT.txt). This is a local candidate, with no App Store submission implied.
