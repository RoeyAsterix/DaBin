Current DaBin 123 — external performance harness
Prepared 12 October 2026. No production sources were copied or changed.

SOURCE BINDING
Use the current campaign's working/native checkout, copied from the source named
by LOCAL_APP_SOURCE.txt. The historical KARI checkout and old dylibs are not the
current product. This harness imports only that native checkout's inventory and
verifies the exact fresh QA module sources, runner, inventory, compiler, SDK,
distribution definitions and binary hashes. Native execution is NOT yet verified.

The only runner adaptations are locating the explicit current native checkout,
keeping the budget/probe/offline controls external, and hashing them with an
external-harness namespace. Config, Swift probe and 57 historical offline tests
are byte-identical to the reviewed October 12 harness. See adaptation-manifest.json
and external-adaptation.patch. No old matcher, archive cache, batching, progressive
image decoder, idle clock or other canceled production implementation is included.

READ-ONLY PLAN / OFFLINE CONTROLS (no compiler or app)
From this campaign directory:
  python3 -B performance-harness/release_performance.py --native working/native plan
  python3 -B performance-harness/test_release_performance.py

These commands have not yet been run for this adaptation. Python AST parsing
passed during preparation. Do not interpret the old controls as a current run.

CURRENT SOURCE QA (requires serial native slot)
From working/native:
  python3 -B scripts/run_qa.py --configuration Release --distribution direct --timeout 180
This is the full current registry (134 suites at preparation: 82 nonfocus, 52 window).
Native focus tests require an unlocked session. --storage-only is partial coverage,
not permission to call a failed full run passing. Repeat selected work by naming
--only; retain every old report. Test module runtime is not shipped-app sandbox
or distribution-signing proof.

CURRENT ZOOM WORKLOAD (requires serial native slot)
From working/native, with a new unique absolute output directory:
  DABIN_ZOOM_PERFORMANCE_SECONDS=30 DABIN_ZOOM_PERFORMANCE_QA_OUTPUT=/absolute/new/zoom30 python3 -B scripts/run_qa.py --configuration Release --distribution direct --only WorkspaceZoomPerformanceTests --timeout 240
The existing current test supports the strict 600-second mixed run:
  DABIN_ZOOM_PERFORMANCE_SECONDS=600 DABIN_ZOOM_PERFORMANCE_QA_OUTPUT=/absolute/new/zoom600 python3 -B scripts/run_qa.py --configuration Release --distribution direct --only WorkspaceZoomPerformanceTests --timeout 900
Clear inherited DABIN_ and DYLD_ overrides except these explicit settings before
launch. In particular, DABIN_ZOOM_PERFORMANCE_FIXED_DATA must be absent for the
mixed 5,000-record / 100-item-burst acceptance workload. Keep the normal OS TMPDIR.
The original input-to-layout p95 <=50 ms and steady-zoom timer p95 <=33 ms stay
unchanged. A full 600-second attempt is not a substitute for a failed 30-second
prerequisite; retain each failure separately. Do not sample/profile alongside an
acceptance run. Any profiling belongs to an explicitly labeled later diagnostic.

RESOURCE WORKLOAD (requires serial native slot; all new output paths)
First obtain a current Release QA core via current scripts/run_qa.py and read the
exact build/qa-cache/<distribution-fullfingerprint> directory from its report.
Never reuse the October 12 canceled branch's module. Then from this campaign:
  python3 -B performance-harness/release_performance.py --native working/native run --module-cache /absolute/current/core --conditions /absolute/current-conditions.json --output /absolute/new/resource-run
The conditions-template.json is an explicit unknown/uncontrolled template, not
operator evidence. Record true current conditions before running. Whole-program
fixture compilation is warnings-as-errors. There are no threshold or record-count
overrides. This run creates only token-owned synthetic archives and private
preferences/pasteboards; it does not launch the installed app or use personal
captures, documents, clipboard contents, screenshots or notification permissions.

Supported workload and unchanged numeric limits:
- 5,000 and 10,000 records; fixed seed11820261012; 20% text/task/link/image/TXT.
- Ten fresh-process composition/layout launches each: p95 <=2,000 ms.
- Sixty distinct exact-ID queries: p95 <=100 ms; cached mean-read p95 <=5 ms.
- Hidden initial/final idle: 120 seconds each, 20-second cooldown; CPU <=1% of one core.
- Startup must drain within600 seconds. An overrun fails; never shorten or skip it.
- Peak RSS / sampled footprint <=512 MiB; settled footprint <=256 MiB; growth <=32 MiB.
- Twelve close/recreate cycles; immutable seed copy/hash proof before each child.
- Additional real AutoCaptureService polls only a private unchanged clipboard every
  350ms for120 seconds after20-second cooldown. Coordinator Auto Capture stays off;
  screenshots stay off. Preference counter is calibrated, metadata and callbacks
  must stay unchanged, and shutdown must stop polling. CPU <=1%; peak512/settled256MiB.
- 22 successful completion receipts required. Missing phases, wrong IDs, input/core
  drift, timeout, changed conditions or incomplete receipts cannot become PASS.

A numerical pass still yields overall NOT_VERIFIED (CLI exit2), because the fixture
is not actual signed-product launch, presented pixels, physical input, full enabled
capture/screenshot idle, reference hardware or battery acceptance. Exit1 means fail.
Fresh evaluation, without native work:
  python3 -B performance-harness/release_performance.py --native working/native evaluate /absolute/run/report.json

CRASH SCENARIOS ALREADY PRESENT IN CURRENT SOURCE (requires serial native slot)
  python3 -B scripts/run_qa.py --configuration Release --distribution direct --only DurabilityStressTests --only ManagementRecoveryTests --timeout 180
These are real owned-child SIGKILL tests for ordinary storage and the newly restored
project/card management transaction. They must retain exact-current source receipts,
reopen assertions and original-byte comparisons. They do not cover physical power
loss. They do NOT establish backup-restore crash recovery. The current source lacks
the old ArchiveRestoreCrashTests and ArchiveResponsivenessTests; those rely on
canceled production APIs and must not be copied wholesale. A separate current-API
synthetic beforeMetadataSave backup SIGKILL reproduction is being prepared by the
security reviewer; keep its failure evidence before proposing any production fix.

ADDITIONAL DIAGNOSTICS
Historical resource-utilization-2026-10-12/measure_process.py can read counters for
an explicitly verified installed PID:
  python3 -B /absolute/resource-utilization-2026-10-12/measure_process.py --pid PID --seconds 120 --label current123-hidden-idle --output /absolute/new/readout.json
It checks process-start identity each sample; verify executable/version/hash before
and after separately. It observes counters only, does not prove provenance by itself.

The historical LongTextResourceProbe.swift is useful for 256 long synthetic documents
and exact search IDs, but its run_probe.py imports release_performance from native/
scripts. It therefore requires a small external harness-binding adaptation before
use against current source. Do not run that historical wrapper directly. Current
large image/PDF/DOC and enabled screenshot workloads are additional missing fixtures;
320x200 PNG/TXT resource results cannot establish those costs.

REFERENCE / PHYSICAL LIMITS
The unchanged target reference is M1 MacBook Air8GiB/macOS14. Historical host was
M5 Pro48GiB/macOS26.6.2, one display and uncontrolled other applications. Signed app
launch requires20 warm samples p95<=2s plus5 separate post-reboot launches max<=3s.
Physical sleep/wake, external display scales, trackpad/keyboard/VoiceOver, actual
permissions/bookmarks/notifications and distribution signing are separate gates.
Battery requires three alternating60-minute app-off/app-on pairs at20–80% charge,
50% brightness60Hz under controlled workload, upper95% added discharge <=0.5W AND
<=2 percentage points/hour. AC process-CPU measurements cannot certify battery.
The battery CLI exists but MUST NOT be invoked as part of a routine local audit;
it requires explicit coordinated six-hour physical conditions and no other DaBin.
