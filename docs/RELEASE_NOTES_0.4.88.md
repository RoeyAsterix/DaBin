# DaBin 0.4.88 (144)

- Restores native keyboard focus in the Search project filter on macOS 27, preserving project scopes and adding direct menu-action and compact-layout coverage.
- Compares unchanged preview text using existing contiguous UTF-8 storage when available, preserving exact Unicode bytes and the original fallback without retaining another text copy.
- Avoids repeated full-list scans while preparing previews and document search at startup, and while repairing the readable archive in the background.
- Resolves queued items through a lookup of current captures. Adding, removing, restoring or refreshing captures invalidates that lookup, so later work uses the current item and rejects stale results.
- Skips unnecessary admission work for ready text/task previews and content that needs no indexing. Preview file checks still follow live-item identity validation.
- Preserves bounded startup and archive-repair slices, cancellation, retries, durable saves and recovery behavior.
- Retains the app-wide zoom switch, image/PDF/document previews, permanent Captions/Day/Week search, upper-left card selection and bulk actions, task planning, project management, rich notes and robot placement options.

Final qualification is pending. The [current QA report](qa/optimization-2026-11-01/REPORT.txt) owns measurements, actual test results, local delivery and open release gates. The [build 143 report](qa/ui-organization-2026-10-29/REPORT.txt) keeps its original UI/zoom and installation scope.
