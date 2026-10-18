# DaBin 0.4.84 (140)

**Source changes; final qualification required.** The central report records exact tested scope, actual delivery and remaining gates.

- Expanded reading uses a dedicated native text reader while preserving complete text, selection and reading anchors through zoom and coupled window resizing.
- Card selectors preserve visible native focus and apply Space/range actions once using the actual input-event modifiers.
- Projects restore a valid visible result after type/date context changes while retaining the final zoom anchor.
- Long-text search retains exact matches and original snippets with bounded previous-line acceleration; oversized lines remain complete.
- Clipboard capture and document indexing share an RTF safety check before native decoding. Rejected RTF-only captures keep their original file, existing plain-text precedence is preserved, and indexing reads stay bounded if a document changes during the read.

The [central report](qa/production-ready-2026-10-17/REPORT.txt) records adopted changes, source-bound results, retained failures and release gates. Strict zoom timing, List warnings, supported hardware/macOS, physical workflows, controlled battery and exact signed-product acceptance require evidence.

Actual installed version and current materials/results are recorded in the central report; historical build 139 delivery keeps its own scope. DaBin remains completely free, with no ads or in-app purchases. The [build 137 Store pack](app-store/submission-pack-0.4.81-137-2026-10-16/README.txt) and screenshots remain historical. No current Apple upload, review submission or approval is claimed.

The [current draft Store pack](app-store/submission-pack-0.4.84-140-2026-10-18/README.txt) contains eight freshly rendered and visually reviewed screenshots with fictional data. It remains a draft while signed-product parity, owner fields and release gates are open.
