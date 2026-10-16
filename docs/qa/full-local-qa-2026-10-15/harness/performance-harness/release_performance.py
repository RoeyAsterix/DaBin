#!/usr/bin/env python3
"""Release performance evidence, with synthetic archives and fail-closed budgets.

Offline: plan; evaluate REPORT; python3 scripts/test_release_performance.py.
Native (exclusive QA slot required): run --module-cache CACHE --output NEW_DIR
  --conditions CONDITIONS.json. This compiles only the standalone probe against
  a verified current Release QA core. It never launches an installed DaBin app.
Battery: battery --prepared RUN_DIR --output NEW_DIR --conditions CONDITIONS.json
  --pair-index 0 (then 1, then 2). Each alternating no-app/app pair takes two
  hours plus startup/cooldown. Recharge and settle between pairs if needed.
  Combine with battery-evaluate PAIR0_REPORT PAIR1_REPORT PAIR2_REPORT.

Conditions JSON must record: operator, backgroundWorkload (description),
displayBrightnessPercent, refreshRateHertz, keyboardBacklightPercent, networkState, roomCelsius,
unlocked, exclusiveBenchmark, fixedDisplaySettings, otherAppsQuiescent.
Unknown numeric conditions may be null and control flags false/null for a local
diagnostic; the result is labeled uncontrolled, never release acceptance.
Battery requires every control. Attestations are distinct from measurements.

Genuine product launch protocol (NOT implemented by this fixture): use an empty
dedicated macOS QA account on the reference Mac, disable account sync/login
items, seed its default DaBin archive with this synthetic corpus, verify archive
and bundle hashes, then measure twenty fresh-process Finder launches to a real
first usable frame using instrumented launch/readiness timestamps. Keep cold
post-reboot and warm-filesystem samples separate. Record auto-capture defaults,
display/energy settings, thermal state, OS/build, and every sample. Do not spoof
HOME or redirect the personal account's live archive. Until a genuine bundle
readiness instrument is audited, that release gate remains NOT_VERIFIED.
"""
import argparse
import ctypes
import datetime as dt
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import plistlib
import queue
import shutil
import statistics
import subprocess
import sys
import threading
import time
import uuid

# The harness is intentionally outside production. Bind the inventory and QA
# core to the explicit current checkout, never the historical donor checkout.
SELF = Path(__file__).resolve()
_native_parser = argparse.ArgumentParser(add_help=False)
_native_parser.add_argument("--native", type=Path, default=SELF.parent.parent / "working/native")
_native_args, _ = _native_parser.parse_known_args()
_NATIVE = _native_args.native.resolve()
if not (_NATIVE / "scripts/project_inventory.py").is_file():
    raise ValueError("Choose the current native checkout with --native")
sys.path.insert(0, str(_NATIVE / "scripts"))
from project_inventory import ROOT, TARGET, hashes, resources, sources
if ROOT.resolve() != _NATIVE:
    raise ValueError("Imported inventory does not belong to the requested checkout")

CONFIG = SELF.parent / "Config/ReleasePerformanceBudgets.json"
PROBE = SELF.parent / "release_performance_probe.swift"
PROTOCOL = 1


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def canonical(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()).hexdigest()


def load(path):
    def bad_constant(value):
        raise ValueError("Non-finite JSON number: " + value)
    return json.loads(Path(path).read_text(), parse_constant=bad_constant)


def save(path, value):
    path = Path(path)
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(json.dumps(value, indent=2, sort_keys=True, allow_nan=False) + "\n")
    temporary.replace(path)


def utc():
    return dt.datetime.now(dt.timezone.utc).isoformat()


def number(value, name, minimum=0):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value < minimum:
        raise ValueError("Invalid " + name)
    return float(value)


def percentile(values, fraction=0.95):
    if not values:
        raise ValueError("Empty percentile sample")
    values = sorted(number(value, "sample") for value in values)
    return values[max(0, math.ceil(len(values) * fraction) - 1)]


def command(argv, timeout=30):
    return subprocess.check_output(argv, text=True, timeout=timeout, stderr=subprocess.STDOUT).strip()


def input_manifest():
    values = hashes(sources() + resources() + [ROOT / "Resources/Info.plist"])
    for path in [ROOT / "scripts/project_inventory.py", ROOT / "scripts/run_qa.py"]:
        values[str(path.relative_to(ROOT))] = digest(path)
    for path in [CONFIG, PROBE, SELF, SELF.parent / "test_release_performance.py"]:
        values["external-harness/" + str(path.relative_to(SELF.parent))] = digest(path)
    return values


def module_receipt(cache):
    cache = Path(cache).resolve()
    stamp = cache / "module-ready.json"
    receipt = load(stamp)
    inputs = receipt["inputs"]
    if inputs["sources"] != hashes(sources(False)):
        raise ValueError("QA core does not match current production sources")
    if inputs["configuration"] != "Release" or inputs["distribution"] not in {"direct", "app-store"} or inputs["target"] != TARGET:
        raise ValueError("A direct or app-store Release arm64 macOS 14 QA core is required")
    definitions = ["DABIN_DIRECT_UPDATES"] if inputs["distribution"] == "direct" else []
    if inputs["compileDefinitions"] != definitions:
        raise ValueError("QA core distribution definitions do not match")
    if inputs["runner"] != digest(ROOT / "scripts/run_qa.py") or inputs["inventory"] != digest(ROOT / "scripts/project_inventory.py"):
        raise ValueError("QA core runner/inventory receipt is stale")
    expected = {name: digest(cache / name) for name in ("libDaBinTestCore.dylib", "DaBinTestCore.swiftmodule")}
    if receipt["outputs"] != expected:
        raise ValueError("QA core output hashes do not match receipt")
    return {"path": str(cache), "receiptSHA256": digest(stamp), "receipt": receipt}


def conditions(path, strict=False):
    value = load(path)
    for key in ("operator", "backgroundWorkload", "networkState"):
        if not isinstance(value.get(key), str) or not value[key].strip():
            raise ValueError("Missing operator condition: " + key)
    for key in ("unlocked", "exclusiveBenchmark", "fixedDisplaySettings", "otherAppsQuiescent"):
        if key not in value or value[key] not in (None, True, False):
            raise ValueError("Missing/invalid operator condition: " + key)
    for key in ("displayBrightnessPercent", "keyboardBacklightPercent"):
        if key not in value or (value[key] is not None and number(value[key], key) > 100):
            raise ValueError("Invalid percent: " + key)
    for key, minimum in (("roomCelsius", 5), ("refreshRateHertz", 1)):
        if key not in value:
            raise ValueError("Missing condition: " + key)
        if value[key] is not None:
            number(value[key], key, minimum=minimum)
    if strict and condition_issues(value):
        raise ValueError("Unverified battery conditions: " + ", ".join(condition_issues(value)))
    return value


def condition_issues(value):
    issues = [key for key in ("unlocked", "exclusiveBenchmark", "fixedDisplaySettings", "otherAppsQuiescent") if value.get(key) is not True]
    issues += [key for key in ("displayBrightnessPercent", "keyboardBacklightPercent", "roomCelsius", "refreshRateHertz") if value.get(key) is None]
    return issues


def host_info():
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise ValueError("Native measurements require arm64 macOS")
    return {"architecture": platform.machine(), "model": command(["sysctl", "-n", "hw.model"]),
            "chip": command(["sysctl", "-n", "machdep.cpu.brand_string"]),
            "memoryBytes": int(command(["sysctl", "-n", "hw.memsize"])),
            "macOS": command(["sw_vers", "-productVersion"]),
            "macOSBuild": command(["sw_vers", "-buildVersion"]),
            "logicalCores": int(command(["sysctl", "-n", "hw.logicalcpu"]))}


def reference_matches(host, reference):
    try:
        return all(host[key] == reference[key] for key in ("architecture", "model", "chip", "memoryBytes", "displayCount")) and int(host["macOS"].split(".")[0]) == reference["macOSMajor"]
    except (KeyError, ValueError, TypeError):
        return False


def owned_directory(parent):
    parent = Path(parent).resolve()
    parent.mkdir(parents=True, exist_ok=False)
    token = uuid.uuid4().hex
    owner = parent / ("dabin-release-perf-" + token)
    owner.mkdir(mode=0o700)
    save(owner / "owner.json", {"protocol": PROTOCOL, "token": token, "createdAtUTC": utc()})
    return owner, token


def tree_hashes(root):
    root = Path(root)
    result = {}
    for path in sorted(root.rglob("*")):
        if path.is_symlink():
            raise ValueError("Synthetic tree contains a symlink")
        if path.is_file():
            result[str(path.relative_to(root))] = digest(path)
    if not result:
        raise ValueError("Empty synthetic archive")
    return result


def clone_synthetic(owner, records, label, expected):
    """Clone only a stopped synthetic store, before the timed child is created.

    SQLite sidecars and production workspace bookkeeping can change on open.
    Independent byte-verified copies keep each launch's starting state equal
    without mistaking those legitimate writes for product data corruption.
    """
    source = owner / f"synthetic-{records}"
    destination = owner / f"synthetic-{records}-{label}"
    if tree_hashes(source) != expected:
        raise ValueError("Immutable synthetic seed changed")
    shutil.copytree(source, destination, copy_function=shutil.copy2)
    actual = tree_hashes(destination)
    if actual != expected:
        raise ValueError("Synthetic working copy differs from its seed")
    save(owner.parent / (destination.name + "-input-receipt.json"), {
        "source": str(source), "destination": str(destination), "verifiedAtUTC": utc(),
        "fingerprint": canonical(actual), "fileCount": len(actual), "inputs": actual,
        "scope": "Verified before child creation; clone preparation excluded from launch timing. Later SQLite/workspace writes are expected."})
    return destination


def prepare(output, cache):
    receipt = module_receipt(cache)
    before = input_manifest()
    if command(["xcrun", "swiftc", "--version"]) != receipt["receipt"]["inputs"]["compiler"]:
        raise ValueError("Current compiler differs from the QA core receipt")
    if command(["xcrun", "--sdk", "macosx", "--show-sdk-version"]) != receipt["receipt"]["inputs"]["sdk"]:
        raise ValueError("Current SDK differs from the QA core receipt")
    wrapped = output / "ReleasePerformanceProbe.swift"
    wrapped.write_text("@testable import DaBinTestCore\n" + PROBE.read_text())
    executable = output / "ReleasePerformanceProbe"
    argv = ["xcrun", "swiftc", "-swift-version", "5", "-target", TARGET, "-parse-as-library",
            "-O", "-whole-module-optimization", "-warnings-as-errors",
            "-module-cache-path", str(output / "module-cache"), "-I", str(cache), "-L", str(cache),
            "-lDaBinTestCore", "-Xlinker", "-rpath", "-Xlinker", str(cache), str(wrapped), "-o", str(executable)]
    for definition in receipt["receipt"]["inputs"]["compileDefinitions"]:
        argv.extend(["-D", definition])
    save(output / "compile-command.json", argv)
    with (output / "compile.log").open("w") as log:
        result = subprocess.run(argv, stdout=log, stderr=subprocess.STDOUT, timeout=300, check=False)
    if result.returncode != 0:
        raise ValueError("Probe compilation failed; compile.log preserved")
    for resource in resources():
        shutil.copy2(resource, output / resource.name)
    if before != input_manifest() or receipt != module_receipt(cache):
        raise ValueError("Inputs changed during compilation")
    result = {"inputs": before, "fingerprint": canonical(before), "module": receipt,
              "probe": str(executable), "probeSHA256": digest(executable), "createdAtUTC": utc(),
              "resourceHashes": {path.name: digest(output / path.name) for path in resources()}}
    save(output / "prepared.json", result)
    return result


def verify_prepared(prepared):
    if prepared["inputs"] != input_manifest() or prepared["fingerprint"] != canonical(prepared["inputs"]):
        raise ValueError("Prepared inputs changed")
    if digest(prepared["probe"]) != prepared["probeSHA256"] or module_receipt(prepared["module"]["path"]) != prepared["module"]:
        raise ValueError("Prepared binary/module changed")
    for name, expected in prepared["resourceHashes"].items():
        if digest(Path(prepared["probe"]).parent / name) != expected:
            raise ValueError("Prepared resource changed: " + name)


class Child:
    """Own one direct child, keep every event and terminate only its PID on error."""
    def __init__(self, prepared, owner, token, operation, count, settings, label, archive=None):
        verify_prepared(prepared)
        self.token, self.events, self.closed = token, [], False
        self.directory = owner.parent / label
        self.directory.mkdir()
        self.request = {"protocol": PROTOCOL, "token": token, "operation": operation,
                        "archive": str(archive or owner / ("synthetic-" + str(count))), "settings": dict(settings, records=count)}
        if archive is not None:
            receipt = owner.parent / (archive.name + "-input-receipt.json")
            self.request["archiveInputReceipt"] = {"path": str(receipt), "sha256": digest(receipt)}
        path = owner / (label + ".json")
        save(path, self.request)
        save(self.directory / "request.json", self.request)
        env = {key: value for key, value in os.environ.items() if not key.startswith(("DABIN_", "DYLD_"))}
        env.update(DABIN_RELEASE_PERF_REQUEST=str(path), DABIN_RELEASE_PERF_TOKEN=token, TZ="UTC", LC_ALL="en_US.UTF-8")
        self.queue = queue.Queue()
        self.stderr = (self.directory / "stderr.log").open("w")
        self.started = time.perf_counter()
        self.process = subprocess.Popen([prepared["probe"]], stdout=subprocess.PIPE, stderr=self.stderr, text=True, env=env)
        self.log = (self.directory / "stdout.jsonl").open("w")
        def reader():
            for line in self.process.stdout:
                self.queue.put((time.perf_counter(), line))
            self.queue.put((time.perf_counter(), None))
        self.reader = threading.Thread(target=reader, daemon=True)
        self.reader.start()

    def until(self, event, seconds):
        deadline = time.monotonic() + seconds
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise ValueError("Probe deadline exceeded waiting for " + event)
            try:
                received, line = self.queue.get(timeout=remaining)
            except queue.Empty as error:
                raise ValueError("Probe deadline exceeded waiting for " + event) from error
            if line is None:
                raise ValueError("Probe ended without " + event)
            self.log.write(line); self.log.flush()
            try:
                value = json.loads(line)
            except json.JSONDecodeError:
                continue  # Unexpected text is retained, never a completion receipt.
            if not isinstance(value, dict) or value.get("token") != self.token or value.get("pid") != self.process.pid:
                raise ValueError("Probe event identity mismatch")
            value["parentElapsedMilliseconds"] = (received - self.started) * 1000
            self.events.append(value)
            if value.get("event") == "error":
                raise ValueError("Probe failed: " + str(value.get("error")))
            if value.get("event") == event:
                return value

    def finish(self, timeout):
        try:
            complete = self.until("complete", timeout)
            code = self.process.wait(timeout=10)
            if code != 0:
                raise ValueError("Probe exited with " + str(code))
            return complete
        finally:
            self.close()

    def close(self):
        if self.closed:
            return
        self.closed = True
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                self.process.kill(); self.process.wait(timeout=10)
        self.reader.join(timeout=2)
        while not self.queue.empty():
            _, line = self.queue.get_nowait()
            if line:
                self.log.write(line)
        self.log.close(); self.stderr.close(); self.process.stdout.close()
        save(self.directory / "receipt.json", {"request": self.request, "events": self.events,
            "returnCode": self.process.returncode, "pid": self.process.pid, "completedAtUTC": utc()})


def resource_values(values, minimum_count=1):
    if not isinstance(values, list) or len(values) < minimum_count:
        raise ValueError("Missing resource samples")
    previous = None
    for sample in values:
        for key in ("monotonicSeconds", "residentBytes", "footprintBytes", "peakResidentBytes"):
            number(sample.get(key), key, minimum=1)
        number(sample.get("cpuSeconds"), "cpuSeconds")
        if sample.get("thermalState") != 0 or sample.get("lowPowerMode") is not False:
            raise ValueError("Non-nominal thermal state or low-power mode")
        if previous and (sample["monotonicSeconds"] <= previous["monotonicSeconds"] or sample["cpuSeconds"] < previous["cpuSeconds"]):
            raise ValueError("Counter discontinuity")
        previous = sample
    return values


def idle_metrics(samples, minimum_seconds):
    values = resource_values(samples, math.floor(minimum_seconds) + 1)
    elapsed = values[-1]["monotonicSeconds"] - values[0]["monotonicSeconds"]
    if elapsed < minimum_seconds or elapsed > minimum_seconds * 1.2:
        raise ValueError("Idle window was short or interrupted")
    if any(b["monotonicSeconds"] - a["monotonicSeconds"] > 2.5 for a, b in zip(values, values[1:])):
        raise ValueError("Idle sample gap suggests sleep/stall")
    return {"cpu": 100 * (values[-1]["cpuSeconds"] - values[0]["cpuSeconds"]) / elapsed,
            "footprint": statistics.median(s["footprintBytes"] for s in values)}


def private_clipboard_metrics(phase, records, final_idle, config):
    policy = config["privateClipboardIdle"]
    if not isinstance(phase, dict):
        raise ValueError("Malformed private clipboard idle phase")
    if phase.get("status") != "complete" or phase.get("scope") != "private-clipboard-service-component" or phase.get("records") != records:
        raise ValueError("Missing/incomplete private clipboard idle phase")
    for key, expected in {"privatePasteboard": True, "stableChangeCount": True,
                          "screenshotsEnabled": False, "coordinatorAutoCaptureEnabled": False,
                          "metadataUnchanged": True, "shutdownVerified": True, "preferenceCounterCalibrated": True}.items():
        if phase.get(key) is not expected:
            raise ValueError("Private clipboard isolation proof missing: " + key)
    for key in ("preferenceMutations", "metadataSaveCount", "captureCallbacks", "serviceErrors"):
        if type(phase.get(key)) is not int or phase[key] != 0:
            raise ValueError("Private clipboard unexpected mutation/failure: " + key)
    if type(phase.get("activationEvents")) is not int or phase["activationEvents"] < 0:
        raise ValueError("Private clipboard activation evidence missing")
    if number(phase.get("pollIntervalSeconds"), "poll interval", minimum=0.001) != policy["pollIntervalSeconds"]:
        raise ValueError("Private clipboard cadence was changed")
    if number(phase.get("cooldownSeconds"), "cooldown") < policy["cooldownSeconds"]:
        raise ValueError("Private clipboard cooldown omitted")
    if not isinstance(phase.get("samples"), list) or any(not isinstance(value, dict) for value in phase["samples"]):
        raise ValueError("Malformed private clipboard resource samples")
    values = resource_values(phase["samples"], policy["seconds"] + 1)
    idle = idle_metrics(values, policy["seconds"])
    if values[0]["monotonicSeconds"] - final_idle[-1]["monotonicSeconds"] < policy["cooldownSeconds"]:
        raise ValueError("Private clipboard phase overlaps prior idle/cooldown")
    calls = phase["providerCallsBySample"]
    if not isinstance(calls, list) or len(calls) != len(values) or calls[0] != 0:
        raise ValueError("Private clipboard poll evidence omitted")
    if any(type(value) is not int or value < 0 for value in calls):
        raise ValueError("Private clipboard malformed poll count")
    # At nominal350ms cadence a1s observation has2-4 timer callbacks. Allow
    # scheduling jitter, but require progress in every observed second; this
    # cannot substitute a manually tight-looped burst for live polling.
    for a, b, first, last in zip(calls, calls[1:], values, values[1:]):
        elapsed = last["monotonicSeconds"] - first["monotonicSeconds"]
        if not 1 <= b - a <= math.ceil(elapsed / policy["pollIntervalSeconds"]) + 1 + phase["activationEvents"]:
            raise ValueError("Private clipboard timer did not poll throughout idle")
    elapsed = values[-1]["monotonicSeconds"] - values[0]["monotonicSeconds"]
    if not elapsed / policy["pollIntervalSeconds"] * 0.8 <= calls[-1] <= elapsed / policy["pollIntervalSeconds"] * 1.2 + phase["activationEvents"]:
        raise ValueError("Private clipboard total cadence proof mismatch")
    return {"privateClipboardIdleCPUPercentOneCore": idle["cpu"],
            "privateClipboardPeakResidentBytes": max(s["peakResidentBytes"] for s in values),
            "privateClipboardPeakSampledFootprintBytes": max(s["footprintBytes"] for s in values),
            "privateClipboardSettledFootprintBytes": idle["footprint"]}


def fixture_metrics(fixture, config):
    size = fixture["records"]
    settings = config["fixture"]
    if size not in settings["records"]:
        raise ValueError("Unexpected fixture size")
    launches = fixture["launches"]
    if len(launches) != settings["launchSamples"] or any(r.get("readiness") != "composition-and-layout-only" or r.get("records") != size for r in launches):
        raise ValueError("Missing/malformed launch samples")
    complete = fixture["measurement"]
    if complete.get("event") != "complete" or complete.get("records") != size:
        raise ValueError("Missing/mismatched completion")
    searches = complete["searches"]
    if len(searches) != settings["searchSamples"] or len({s["query"] for s in searches}) != len(searches):
        raise ValueError("Missing/distinct search samples")
    for index, sample in enumerate(searches):
        expected = len(range(index, size, 97))
        if sample.get("query") != f"cohort{index:03}" or sample.get("matches") != expected or sample.get("exactUUIDSetVerified") is not True or sample.get("cachedReads") != settings["cachedReadsPerSample"]:
            raise ValueError("Search correctness evidence mismatch")
    if len(complete["cycles"]) != settings["memoryCycles"]:
        raise ValueError("Missing memory cycles")
    initial = idle_metrics(complete["initialIdle"], settings["idleSeconds"])
    final = idle_metrics(complete["finalIdle"], settings["idleSeconds"])
    samples = resource_values(complete["samples"], 2)
    for cycle in complete["cycles"]:
        resource_values([cycle["resource"]])
    private_metrics = private_clipboard_metrics(complete["privateClipboardIdle"], size, complete["finalIdle"], config)
    return {**private_metrics, "fixtureLaunchP95Milliseconds": percentile([r["parentElapsedMilliseconds"] for r in launches]),
            "searchColdP95Milliseconds": percentile([s["coldMilliseconds"] for s in searches]),
            "searchCachedP95Milliseconds": percentile([s["cachedMeanMilliseconds"] for s in searches]),
            "peakResidentBytes": max(s["peakResidentBytes"] for s in samples),
            "peakSampledFootprintBytes": max(s["footprintBytes"] for s in samples),
            "settledFootprintBytes": final["footprint"], "memoryGrowthBytes": max(0, final["footprint"] - initial["footprint"]),
            "idleCPUPercentOneCore": max(initial["cpu"], final["cpu"])}


def receipt_reference(child, kind, records, index=None):
    path = child.directory / "receipt.json"
    return {"path": str(path), "sha256": digest(path), "kind": kind, "records": records, "index": index}


def verify_native_receipts(report, config):
    prepared = report["prepared"]
    verify_prepared(prepared)
    entries = report["nativeReceipts"]
    expected_count = len(config["fixture"]["records"]) * (config["fixture"]["launchSamples"] + 1)
    if len(entries) != expected_count or len({e["path"] for e in entries}) != expected_count:
        raise ValueError("Missing or duplicated native receipts")
    seen = set()
    output = Path(prepared["probe"]).parent.resolve()
    fixtures = {fixture["records"]: fixture for fixture in report["fixtures"]}
    for entry in entries:
        key = (entry["kind"], entry["records"], entry["index"])
        if key in seen:
            raise ValueError("Duplicate native receipt scope")
        seen.add(key)
        path = Path(entry["path"]).resolve()
        if not path.is_relative_to(output) or digest(path) != entry["sha256"]:
            raise ValueError("Native receipt hash/path mismatch")
        receipt = load(path)
        request = receipt["request"]
        events = receipt["events"]
        if receipt["returnCode"] != 0 or request["operation"] != entry["kind"] or request["settings"]["records"] != entry["records"]:
            raise ValueError("Native receipt failed or has wrong scope")
        if len(request["token"]) != 32 or not events or any(e.get("token") != request["token"] or e.get("pid") != receipt["pid"] for e in events):
            raise ValueError("Native receipt identity mismatch")
        if events[-1].get("event") != "complete" or any(e.get("event") == "error" for e in events):
            raise ValueError("Native receipt lacks successful completion")
        fixture = fixtures[entry["records"]]
        if entry["kind"] == "launch":
            ready = [event for event in events if event.get("event") == "ready"]
            if len(ready) != 1 or ready[0] != fixture["launches"][entry["index"]]:
                raise ValueError("Launch report differs from native receipt")
        elif entry["kind"] == "measure":
            if events[-1] != fixture["measurement"]:
                raise ValueError("Resource report differs from native receipt")
        else:
            raise ValueError("Unexpected receipt operation")


def evaluate(report, config):
    result = {"status": "NOT_VERIFIED", "referenceHardwareMatched": reference_matches(report.get("host", {}), config["reference"]),
              "budgetStatus": config["status"], "fixtures": [], "requiredUnverifiedCoverage": config["requiredUnverifiedCoverage"],
              "unchangedRequiredGates": config["unchangedRequiredGates"]}
    result["unverifiedRunConditions"] = condition_issues(report.get("conditions", {}))
    result["measurementQualification"] = "controlled_fixture" if not result["unverifiedRunConditions"] else "diagnostic_uncontrolled_conditions"
    failures = []
    if report.get("schemaVersion") != PROTOCOL or report.get("status") != "measured" or report.get("inputsUnchanged") is not True:
        failures.append("Report incomplete or inputs changed")
    if report.get("configSHA256") != digest(CONFIG) or report.get("config") != config:
        failures.append("Budget configuration does not match the evidence")
    try:
        prepared = report["prepared"]
        if prepared["inputs"] != input_manifest() or prepared["fingerprint"] != canonical(prepared["inputs"]):
            failures.append("Source fingerprint is missing or no longer current")
        if report.get("completionReceiptCount") != len(config["fixture"]["records"]) * (config["fixture"]["launchSamples"] + 1):
            failures.append("Native successful-completion receipts omitted")
        verify_native_receipts(report, config)
    except (KeyError, TypeError, ValueError, IndexError, OSError) as error:
        failures.append("Source/native provenance missing or malformed: " + str(error))
    fixtures = report.get("fixtures", [])
    if sorted(f.get("records", -1) for f in fixtures) != sorted(config["fixture"]["records"]):
        failures.append("Both exact 5000- and 10000-record fixtures are required")
    for fixture in fixtures:
        item = {"records": fixture.get("records"), "gates": {}}
        try:
            metrics = fixture_metrics(fixture, config)
            for key, observed in metrics.items():
                maximum = number(config["budgets"][key]["maximum"], "budget")
                item["gates"][key] = {"observed": observed, "maximum": maximum,
                    "status": "PASS_ON_MEASURED_HOST" if observed <= maximum else "FAIL"}
                if observed > maximum:
                    failures.append(f"{fixture['records']} {key} exceeded budget")
        except (KeyError, TypeError, ValueError) as error:
            item["invalid"] = str(error); failures.append("Invalid fixture evidence: " + str(error))
        result["fixtures"].append(item)
    result["failures"] = failures
    result["status"] = "FAIL" if failures else "NOT_VERIFIED"
    result["observedFixtureBudgetsPass"] = bool(fixtures) and not failures
    # Deliberately no overall PASS: real bundle launch, physical interaction,
    # existing zoom, full enabled-product idle and battery are independent evidence.
    return result


def run(args):
    config = load(CONFIG)
    selected_conditions = conditions(args.conditions)
    owner, token = owned_directory(args.output)
    output = owner.parent
    report = {"schemaVersion": PROTOCOL, "startedAtUTC": utc(), "status": "running", "config": config,
        "configSHA256": digest(CONFIG), "conditions": selected_conditions, "host": host_info(), "fixtures": [],
        "limitations": config["requiredUnverifiedCoverage"], "completionReceiptCount": 0, "nativeReceipts": [],
        "scope": "Isolated Release QA-core production composition; synthetic data; no shipped application launch"}
    save(output / "report.json", report)
    try:
        prepared = prepare(output, Path(args.module_cache).resolve())
        report["prepared"] = prepared
        settings = config["fixture"]
        for size in settings["records"]:
            child = Child(prepared, owner, token, "seed", size, settings, f"seed-{size}")
            try:
                child.until("seeded", 300)
                if child.process.wait(timeout=10) != 0:
                    raise ValueError("Seed failed")
            finally:
                child.close()
            seed_hashes = tree_hashes(owner / f"synthetic-{size}")
            save(output / f"seed-{size}-manifest.json", seed_hashes)
            fixture = {"records": size, "seedFingerprint": canonical(seed_hashes), "launches": []}
            report["fixtures"].append(fixture)
            for index in range(settings["launchSamples"]):
                archive = clone_synthetic(owner, size, f"launch-{index:02}", seed_hashes)
                child = Child(prepared, owner, token, "launch", size, settings, f"launch-{size}-{index:02}", archive=archive)
                try:
                    ready = child.until("ready", 120)
                    child.finish(10)
                    report["completionReceiptCount"] += 1
                finally:
                    child.close()
                if report["host"].get("displayCount", ready["displayCount"]) != ready["displayCount"]:
                    raise ValueError("Display topology changed")
                report["host"]["displayCount"] = ready["displayCount"]
                fixture["launches"].append(ready)
                report["nativeReceipts"].append(receipt_reference(child, "launch", size, index))
            archive = clone_synthetic(owner, size, "measure", seed_hashes)
            child = Child(prepared, owner, token, "measure", size, settings, f"measure-{size}", archive=archive)
            try:
                fixture["measurement"] = child.finish(settings["settleTimeoutSeconds"] + settings["idleSeconds"] * 2 + config["privateClipboardIdle"]["seconds"] + config["privateClipboardIdle"]["cooldownSeconds"] + 180)
                report["completionReceiptCount"] += 1
            finally:
                child.close()
            report["nativeReceipts"].append(receipt_reference(child, "measure", size))
            save(output / "report.json", report)
        verify_prepared(prepared)
        report["inputsUnchanged"] = True
        report["status"] = "measured"
    except Exception as error:
        report["status"] = "error"; report["error"] = str(error); report["inputsUnchanged"] = False
    report["finishedAtUTC"] = utc()
    report["evaluation"] = evaluate(report, config)
    save(output / "report.json", report)
    print(json.dumps({"report": str(output / "report.json"), "status": report["evaluation"]["status"]}))
    return 1 if report["evaluation"]["status"] == "FAIL" else 2


def native_power_conditions():
    """Read public Foundation/CoreGraphics APIs in the telemetry parent itself.

    No DaBin process is needed for the baseline. A display reporting unknown or
    variable refresh is unsupported, never silently treated as fixed 60 Hz.
    """
    ctypes.CDLL("/System/Library/Frameworks/Foundation.framework/Foundation")
    objc = ctypes.CDLL("/usr/lib/libobjc.A.dylib")
    objc.objc_getClass.argtypes = [ctypes.c_char_p]; objc.objc_getClass.restype = ctypes.c_void_p
    objc.sel_registerName.argtypes = [ctypes.c_char_p]; objc.sel_registerName.restype = ctypes.c_void_p
    send_object = ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p)(("objc_msgSend", objc))
    send_integer = ctypes.CFUNCTYPE(ctypes.c_long, ctypes.c_void_p, ctypes.c_void_p)(("objc_msgSend", objc))
    send_bool = ctypes.CFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)(("objc_msgSend", objc))
    process = send_object(objc.objc_getClass(b"NSProcessInfo"), objc.sel_registerName(b"processInfo"))
    if not process:
        raise ValueError("Native power conditions unavailable")
    thermal = send_integer(process, objc.sel_registerName(b"thermalState"))
    low_power = send_bool(process, objc.sel_registerName(b"isLowPowerModeEnabled"))
    cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
    displays = (ctypes.c_uint32 * 16)(); count = ctypes.c_uint32()
    cg.CGGetActiveDisplayList.argtypes = [ctypes.c_uint32, ctypes.POINTER(ctypes.c_uint32), ctypes.POINTER(ctypes.c_uint32)]
    cg.CGGetActiveDisplayList.restype = ctypes.c_int32
    if cg.CGGetActiveDisplayList(16, displays, ctypes.byref(count)) != 0 or not 1 <= count.value < 16:
        raise ValueError("Display telemetry unavailable")
    cg.CGDisplayCopyDisplayMode.argtypes = [ctypes.c_uint32]; cg.CGDisplayCopyDisplayMode.restype = ctypes.c_void_p
    cg.CGDisplayModeGetRefreshRate.argtypes = [ctypes.c_void_p]; cg.CGDisplayModeGetRefreshRate.restype = ctypes.c_double
    cg.CGDisplayModeRelease.argtypes = [ctypes.c_void_p]
    refresh = []
    for display in displays[:count.value]:
        mode = cg.CGDisplayCopyDisplayMode(display)
        if not mode:
            raise ValueError("Display mode unavailable")
        refresh.append(cg.CGDisplayModeGetRefreshRate(mode)); cg.CGDisplayModeRelease(mode)
    return {"thermalState": thermal, "lowPowerMode": bool(low_power), "displayCount": count.value, "refreshRatesHertz": refresh}


def battery_sample():
    raw = subprocess.check_output(["/usr/sbin/ioreg", "-a", "-r", "-c", "AppleSmartBattery"], timeout=10)
    values = plistlib.loads(raw)
    if len(values) != 1:
        raise ValueError("A single internal battery is required")
    battery = values[0]
    # Whitelist telemetry: never persist serial numbers or the complete registry.
    return {"monotonicSeconds": time.monotonic(), "wallUTC": utc(), **native_power_conditions(),
            "capacityMilliampHours": battery.get("AppleRawCurrentCapacity"),
            "maxCapacityMilliampHours": battery.get("AppleRawMaxCapacity"),
            "voltageMillivolts": battery.get("Voltage"),
            "temperatureCelsius": (battery["Temperature"] / 100 if "Temperature" in battery else None),
            "externalConnected": battery.get("ExternalConnected"), "charging": battery.get("IsCharging")}


def battery_window(samples, config):
    policy = config["battery"]
    expected = math.floor(policy["windowSeconds"] / policy["sampleSeconds"]) + 1
    if len(samples) < expected:
        raise ValueError("Battery window is incomplete")
    for item in samples:
        cap = number(item.get("capacityMilliampHours"), "raw battery capacity", 1)
        maximum = number(item.get("maxCapacityMilliampHours"), "raw maximum capacity", 1)
        voltage = number(item.get("voltageMillivolts"), "voltage", 5000)
        temp = number(item.get("temperatureCelsius"), "battery temperature", 5)
        number(item.get("monotonicSeconds"), "battery time", 1)
        if voltage > 25000 or temp > 60 or item.get("externalConnected") is not False or item.get("charging") is not False:
            raise ValueError("Invalid voltage/temperature or battery not continuously discharging")
        if not policy["minimumSOCPercent"] <= 100 * cap / maximum <= policy["maximumSOCPercent"]:
            raise ValueError("Battery state of charge outside controlled range")
        if item.get("thermalState") != 0 or item.get("lowPowerMode") is not False or item.get("displayCount") != 1:
            raise ValueError("Thermal, power or display conditions invalid")
        if len(item.get("refreshRatesHertz", [])) != 1 or abs(number(item["refreshRatesHertz"][0], "refresh rate", 1) - policy["refreshRateHertz"]) > 0.5:
            raise ValueError("Fixed 60 Hz display mode unverified")
        if item["maxCapacityMilliampHours"] != samples[0]["maxCapacityMilliampHours"]:
            raise ValueError("Battery gauge recalibrated full-charge capacity")
    elapsed = samples[-1]["monotonicSeconds"] - samples[0]["monotonicSeconds"]
    if not policy["windowSeconds"] <= elapsed <= policy["windowSeconds"] * 1.02:
        raise ValueError("Battery window duration was short or interrupted")
    if max(s["temperatureCelsius"] for s in samples) - min(s["temperatureCelsius"] for s in samples) > policy["maximumTemperatureCelsiusDrift"]:
        raise ValueError("Battery temperature drift")
    energy_wh = 0
    for first, last in zip(samples, samples[1:]):
        interval = last["monotonicSeconds"] - first["monotonicSeconds"]
        delta = first["capacityMilliampHours"] - last["capacityMilliampHours"]
        if not 0 < interval <= policy["sampleSeconds"] * 1.5 or delta < 0:
            raise ValueError("Battery counter reversal or sample gap")
        energy_wh += delta * (first["voltageMillivolts"] + last["voltageMillivolts"]) / 2_000_000
    if energy_wh <= 0:
        raise ValueError("Battery discharge below telemetry resolution")
    mean_voltage = statistics.mean(s["voltageMillivolts"] for s in samples)
    quantization_watts = 2 * policy["capacityQuantumMilliampHours"] * mean_voltage / 1_000_000 / (elapsed / 3600)
    if quantization_watts > policy["maximumQuantizationWatts"]:
        raise ValueError("Battery counter resolution insufficient for budget")
    return {"watts": energy_wh / (elapsed / 3600), "quantizationWatts": quantization_watts,
            "percentagePointsPerHour": 100 * (samples[0]["capacityMilliampHours"] - samples[-1]["capacityMilliampHours"]) / samples[0]["maxCapacityMilliampHours"] / (elapsed / 3600),
            "quantizationPercentagePointsPerHour": 200 * policy["capacityQuantumMilliampHours"] / samples[0]["maxCapacityMilliampHours"] / (elapsed / 3600),
            "durationSeconds": elapsed, "energyWh": energy_wh}


def evaluate_battery(windows, config):
    if len(windows) != config["battery"]["pairs"] * 2:
        raise ValueError("Three complete alternating battery pairs required")
    pairs, baselines, errors, percentage_pairs, percentage_errors = [], [], [], [], []
    for index in range(config["battery"]["pairs"]):
        pair = windows[index * 2:index * 2 + 2]
        expected_order = ["baseline", "fixture"] if index % 2 == 0 else ["fixture", "baseline"]
        if [item.get("kind") for item in pair] != expected_order:
            raise ValueError("Battery paired order mismatch")
        metrics = {item["kind"]: battery_window(item["samples"], config) for item in pair}
        baselines.append(metrics["baseline"]["watts"])
        pairs.append(metrics["fixture"]["watts"] - metrics["baseline"]["watts"])
        errors.append(sum(value["quantizationWatts"] for value in metrics.values()))
        percentage_pairs.append(metrics["fixture"]["percentagePointsPerHour"] - metrics["baseline"]["percentagePointsPerHour"])
        percentage_errors.append(sum(value["quantizationPercentagePointsPerHour"] for value in metrics.values()))
    if max(baselines) - min(baselines) > config["battery"]["maximumPairBaselineDriftWatts"]:
        raise ValueError("Whole-machine baseline drift is too large")
    half_width = config["battery"]["studentTCritical95DF2"] * statistics.stdev(pairs) / math.sqrt(len(pairs)) + max(errors)
    if half_width > config["battery"]["maximumConfidenceHalfWidthWatts"]:
        raise ValueError("Battery estimate too noisy for acceptance")
    mean = statistics.mean(pairs)
    upper = max(0, mean + half_width)
    maximum = config["budgets"]["pairedBatteryIncrementalWattsUpper95"]["maximum"]
    percentage_half_width = config["battery"]["studentTCritical95DF2"] * statistics.stdev(percentage_pairs) / math.sqrt(len(percentage_pairs)) + max(percentage_errors)
    if percentage_half_width > config["battery"]["maximumConfidenceHalfWidthPercentagePointsPerHour"]:
        raise ValueError("Battery percentage estimate too noisy for acceptance")
    percentage_upper = max(0, statistics.mean(percentage_pairs) + percentage_half_width)
    percentage_maximum = config["budgets"]["pairedBatteryPercentagePointsPerHourUpper95"]["maximum"]
    return {"status": "PASS_ON_MEASURED_HOST" if upper <= maximum and percentage_upper <= percentage_maximum else "FAIL", "pairedDifferencesWatts": pairs,
            "pairedDifferencesPercentagePointsPerHour": percentage_pairs,
            "percentagePointsPerHourUpper95": percentage_upper, "percentagePointsPerHourMaximum": percentage_maximum,
            "meanIncrementalWatts": mean, "confidenceHalfWidthWatts": half_width, "upper95Watts": upper,
            "maximum": maximum, "scope": "Whole-machine paired estimate; does not establish per-process attribution"}


def assert_no_other_dabin(allowed_pid=None):
    lines = command(["/bin/ps", "-axo", "pid=,comm="]).splitlines()
    for line in lines:
        fields = line.strip().split(None, 1)
        if len(fields) == 2 and int(fields[0]) != allowed_pid and Path(fields[1]).name in {"DaBin", "ReleasePerformanceProbe"}:
            raise ValueError("Another DaBin/probe process prevents the no-app battery baseline")


def battery(args):
    config = load(CONFIG)
    prepared = load(Path(args.prepared) / "prepared.json")
    verify_prepared(prepared)
    selected_conditions = conditions(args.conditions, strict=True)
    if selected_conditions["displayBrightnessPercent"] != config["battery"]["brightnessPercent"] or selected_conditions["refreshRateHertz"] != config["battery"]["refreshRateHertz"]:
        raise ValueError("Battery requires operator-fixed brightness 50% and refresh 60 Hz")
    owner, token = owned_directory(args.output)
    output = owner.parent
    report = {"schemaVersion": PROTOCOL, "status": "running", "startedAtUTC": utc(), "host": host_info(),
        "conditions": selected_conditions, "prepared": prepared, "config": config, "configSHA256": digest(CONFIG),
        "records": 5000, "pairIndex": args.pair_index, "windows": [], "baseline": "Python telemetry only; no DaBin or probe process",
        "limitations": ["Battery gauges estimate whole-machine discharge", "Brightness, radio state and other workload require operator control", "Only hidden synthetic composition with capture disabled; not all product modes"]}
    save(output / "battery-report.json", report)
    child = None
    try:
        assert_no_other_dabin()
        settings = config["fixture"]
        child = Child(prepared, owner, token, "seed", 5000, settings, "seed-5000")
        child.until("seeded", 300)
        if child.process.wait(timeout=10) != 0:
            raise ValueError("Battery seed failed")
        child.close(); child = None
        seed_hashes = tree_hashes(owner / "synthetic-5000")
        save(output / "seed-manifest.json", seed_hashes)
        for index in [args.pair_index]:
            kinds = ["baseline", "fixture"] if index % 2 == 0 else ["fixture", "baseline"]
            for kind in kinds:
                assert_no_other_dabin()
                if kind == "fixture":
                    hold = config["battery"]["windowSeconds"] + 30
                    archive = clone_synthetic(owner, 5000, f"pair-{index}", seed_hashes)
                    child = Child(prepared, owner, token, "hold", 5000, dict(settings, holdSeconds=hold), f"pair-{index}-{kind}", archive=archive)
                    ready = child.until("ready", 120)
                    report["host"]["displayCount"] = ready["displayCount"]
                    child.until("idle-ready", settings["settleTimeoutSeconds"] + settings["cooldownSeconds"] + 30)
                else:
                    # Identical cooldown, but no hidden AppKit/probe baseline.
                    time.sleep(settings["cooldownSeconds"])
                window = {"pair": index, "kind": kind, "startedAtUTC": utc(), "samples": []}
                report["windows"].append(window)
                start = time.monotonic()
                for sample_index in range(config["battery"]["windowSeconds"] // config["battery"]["sampleSeconds"] + 1):
                    delay = start + sample_index * config["battery"]["sampleSeconds"] - time.monotonic()
                    if delay > 0:
                        time.sleep(delay)
                    assert_no_other_dabin(child.process.pid if child else None)
                    if child and child.process.poll() is not None:
                        raise ValueError("Fixture exited during battery measurement")
                    window["samples"].append(battery_sample())
                    save(output / "battery-report.json", report)
                window["metrics"] = battery_window(window["samples"], config)
                if child:
                    completion = child.finish(45)
                    resource_values(completion["samples"], config["battery"]["windowSeconds"])
                    window["nativeReceiptSHA256"] = digest(child.directory / "receipt.json")
                    child = None
                verify_prepared(prepared)
        report["referenceHardwareMatched"] = reference_matches(report["host"], config["reference"])
        report["status"] = "measured"
        report["inputsUnchanged"] = True
        report["releaseBatteryStatus"] = "NOT_VERIFIED"  # One pair cannot establish acceptance.
    except Exception as error:
        report["status"] = "error"; report["error"] = str(error); report["releaseBatteryStatus"] = "NOT_VERIFIED"
    finally:
        if child:
            child.close()
    report["finishedAtUTC"] = utc()
    save(output / "battery-report.json", report)
    print(json.dumps({"report": str(output / "battery-report.json"), "status": report["releaseBatteryStatus"]}))
    return 1 if report["status"] == "error" or report.get("evaluation", {}).get("status") == "FAIL" else 2


def combine_battery(paths, config):
    reports = [load(path) for path in paths]
    if len(reports) != 3 or [r.get("pairIndex") for r in reports] != [0, 1, 2]:
        raise ValueError("Supply exactly chronological pair reports 0,1,2")
    windows = []
    for report in reports:
        if report.get("status") != "measured" or report.get("inputsUnchanged") is not True or report.get("config") != config or report.get("configSHA256") != digest(CONFIG):
            raise ValueError("Incomplete/stale battery pair")
        verify_prepared(report["prepared"])
        if report["prepared"] != reports[0]["prepared"] or report["host"] != reports[0]["host"] or report["conditions"] != reports[0]["conditions"]:
            raise ValueError("Battery pair hardware/binary/conditions differ")
        windows.extend(report["windows"])
    for earlier, later in zip(reports, reports[1:]):
        if dt.datetime.fromisoformat(earlier["finishedAtUTC"]) >= dt.datetime.fromisoformat(later["startedAtUTC"]):
            raise ValueError("Battery sessions overlap or are out of order")
    evaluation = evaluate_battery(windows, config)
    reference = reference_matches(reports[0]["host"], config["reference"])
    return {"evaluation": evaluation, "referenceHardwareMatched": reference,
            "releaseBatteryStatus": evaluation["status"] if reference else "NOT_VERIFIED",
            "reports": [{"path": str(Path(path).resolve()), "sha256": digest(path)} for path in paths]}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--native", type=Path, default=ROOT,
                        help="Current native checkout; only harness files live outside it")
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("plan", help="Print budgets and pending gates; no native activity")
    native = commands.add_parser("run", help="Compile/run isolated probe; exclusive native slot required")
    native.add_argument("--module-cache", required=True)
    native.add_argument("--output", required=True)
    native.add_argument("--conditions", required=True)
    energy = commands.add_parser("battery", help="Explicit two-hour controlled battery pair")
    energy.add_argument("--prepared", required=True)
    energy.add_argument("--output", required=True)
    energy.add_argument("--conditions", required=True)
    energy.add_argument("--pair-index", type=int, choices=[0, 1, 2], required=True)
    energy_evaluation = commands.add_parser("battery-evaluate", help="Combine three controlled pairs; no native work")
    energy_evaluation.add_argument("reports", nargs=3)
    evaluation = commands.add_parser("evaluate", help="Offline re-evaluation, never invent missing evidence")
    evaluation.add_argument("report")
    args = parser.parse_args()
    if args.action == "plan":
        print(json.dumps(load(CONFIG), indent=2)); return 0
    if args.action == "evaluate":
        result = evaluate(load(args.report), load(CONFIG))
        print(json.dumps(result, indent=2)); return 1 if result["status"] == "FAIL" else 2
    if args.action == "run":
        return run(args)
    if args.action == "battery-evaluate":
        result = combine_battery(args.reports, load(CONFIG))
        print(json.dumps(result, indent=2)); return 1 if result["evaluation"]["status"] == "FAIL" else 2
    return battery(args)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print("Performance evidence not verified: " + str(error), file=sys.stderr)
        sys.exit(1)
