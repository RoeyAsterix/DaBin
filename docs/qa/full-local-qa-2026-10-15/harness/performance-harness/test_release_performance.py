#!/usr/bin/env python3
"""Offline adversarial controls for the release performance evidence gate.

These tests validate the harness, not native DaBin performance. No app, compiler,
GUI, telemetry API or personal archive is used. Native controls remain required.
"""
import copy
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import release_performance as perf


def sample(index, cpu_rate=0.005, footprint=100_000_000):
    return {"monotonicSeconds": 1000 + index, "cpuSeconds": 10 + index * cpu_rate,
            "residentBytes": footprint, "footprintBytes": footprint,
            "peakResidentBytes": 150_000_000, "thermalState": 0, "lowPowerMode": False}


def fixture(config, size):
    settings = config["fixture"]
    initial = [sample(index) for index in range(settings["idleSeconds"] + 1)]
    final = [sample(index + 300) for index in range(settings["idleSeconds"] + 1)]
    private_idle = {"status": "complete", "scope": "private-clipboard-service-component", "records": size,
        "pollIntervalSeconds": 0.35, "cooldownSeconds": 20,
        "samples": [sample(index + 440) for index in range(121)],
        "providerCallsBySample": [math.floor(index / 0.35) for index in range(121)],
        "privatePasteboard": True, "stableChangeCount": True, "screenshotsEnabled": False,
        "coordinatorAutoCaptureEnabled": False, "metadataUnchanged": True,
        "preferenceMutations": 0, "metadataSaveCount": 0, "captureCallbacks": 0,
        "serviceErrors": 0, "activationEvents": 0, "shutdownVerified": True, "preferenceCounterCalibrated": True}
    searches = [{"query": f"cohort{index:03}", "coldMilliseconds": 10,
        "cachedMeanMilliseconds": 0.1, "matches": len(range(index, size, 97)),
        "exactUUIDSetVerified": True, "cachedReads": settings["cachedReadsPerSample"]}
        for index in range(settings["searchSamples"])]
    return {"records": size,
        "launches": [{"readiness": "composition-and-layout-only", "records": size,
            "parentElapsedMilliseconds": 1000} for _ in range(settings["launchSamples"])],
        "measurement": {"event": "complete", "records": size, "initialIdle": initial, "finalIdle": final,
            "samples": initial + final, "searches": searches, "privateClipboardIdle": private_idle,
            "cycles": [{"cycle": index + 1, "resource": sample(200 + index)} for index in range(settings["memoryCycles"])]}}


def battery_samples(config, loss=100):
    policy = config["battery"]
    steps = policy["windowSeconds"] // policy["sampleSeconds"]
    return [{"monotonicSeconds": 1000 + index * policy["sampleSeconds"],
        "capacityMilliampHours": 3500 - loss * index / steps, "maxCapacityMilliampHours": 5000,
        "voltageMillivolts": 12000, "temperatureCelsius": 30,
        "externalConnected": False, "charging": False, "thermalState": 0,
        "lowPowerMode": False, "displayCount": 1, "refreshRatesHertz": [60]} for index in range(steps + 1)]


class ReleasePerformanceGateTests(unittest.TestCase):
    def setUp(self):
        self.config = perf.load(perf.CONFIG)
        inputs = perf.input_manifest()
        reference = self.config["reference"]
        self.report = {"schemaVersion": 1, "status": "measured", "inputsUnchanged": True,
            "config": self.config, "configSHA256": perf.digest(perf.CONFIG),
            "prepared": {"inputs": inputs, "fingerprint": perf.canonical(inputs)},
            "completionReceiptCount": len(self.config["fixture"]["records"]) * (self.config["fixture"]["launchSamples"] + 1),
            "host": {**reference, "macOS": "14.7.1"},
            "fixtures": [fixture(self.config, size) for size in self.config["fixture"]["records"]]}
        # Metric controls use generated observations. Real receipt validation
        # has separate tests below and is never waived in the production CLI.
        self.real_receipt_verifier = perf.verify_native_receipts
        patcher = patch.object(perf, "verify_native_receipts")
        self.receipt_verifier = patcher.start()
        self.addCleanup(patcher.stop)

    def evaluate(self):
        return perf.evaluate(self.report, self.config)

    def test_valid_fixture_cannot_claim_release_pass(self):
        result = self.evaluate()
        self.assertTrue(result["observedFixtureBudgetsPass"])
        self.assertEqual(result["status"], "NOT_VERIFIED")
        self.assertTrue(result["referenceHardwareMatched"])
        self.assertIn("Genuine shipped-bundle", result["requiredUnverifiedCoverage"][0])

    def test_faster_mac_is_never_reference_acceptance(self):
        self.report["host"].update(chip="Apple M5 Pro", memoryBytes=48 * 1024 ** 3, macOS="26.6.2")
        result = self.evaluate()
        self.assertFalse(result["referenceHardwareMatched"])
        self.assertEqual(result["status"], "NOT_VERIFIED")

    def test_uncontrolled_current_host_is_labeled(self):
        self.report["conditions"] = {"unlocked": True, "exclusiveBenchmark": True,
            "fixedDisplaySettings": False, "otherAppsQuiescent": False,
            "displayBrightnessPercent": None, "keyboardBacklightPercent": None,
            "roomCelsius": None, "refreshRateHertz": None}
        self.assertEqual(self.evaluate()["measurementQualification"], "diagnostic_uncontrolled_conditions")
        self.assertEqual(self.evaluate()["status"], "NOT_VERIFIED")

    def test_bad_receipt_hash_invalidates_report(self):
        self.receipt_verifier.side_effect = ValueError("Native receipt hash/path mismatch")
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_real_native_receipt_validation_rejects_tampering_and_child_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            token, pid = "a" * 32, 1234
            ready = {"event": "ready", "token": token, "pid": pid}
            complete = {"event": "complete", "token": token, "pid": pid}
            fixture = {"records": 5000, "launches": [ready], "measurement": complete}
            config = {"fixture": {"records": [5000], "launchSamples": 1}}
            report = {"prepared": {"probe": str(output / "probe")}, "fixtures": [fixture], "nativeReceipts": []}
            for kind, events, index in [("launch", [ready, complete], 0), ("measure", [complete], None)]:
                path = output / (kind + ".json")
                perf.save(path, {"request": {"token": token, "operation": kind, "settings": {"records": 5000}},
                    "pid": pid, "returnCode": 0, "events": events})
                report["nativeReceipts"].append({"path": str(path), "sha256": perf.digest(path), "kind": kind, "records": 5000, "index": index})
            with patch.object(perf, "verify_prepared"):
                self.real_receipt_verifier(report, config)
                path.write_text(path.read_text() + " ")
                with self.assertRaisesRegex(ValueError, "hash/path"):
                    self.real_receipt_verifier(report, config)
                value = perf.load(path); value["returnCode"] = 1; perf.save(path, value)
                report["nativeReceipts"][-1]["sha256"] = perf.digest(path)
                with self.assertRaisesRegex(ValueError, "failed or has wrong scope"):
                    self.real_receipt_verifier(report, config)

    def test_app_store_module_definitions_and_output_hashes(self):
        with tempfile.TemporaryDirectory() as directory:
            cache = Path(directory)
            for name in ("libDaBinTestCore.dylib", "DaBinTestCore.swiftmodule"):
                (cache / name).write_bytes(b"offline fixture only")
            value = {"inputs": {"sources": {}, "configuration": "Release", "distribution": "app-store",
                "target": perf.TARGET, "compileDefinitions": [], "runner": perf.digest(perf.ROOT / "scripts/run_qa.py"),
                "inventory": perf.digest(perf.ROOT / "scripts/project_inventory.py")},
                "outputs": {name: perf.digest(cache / name) for name in ("libDaBinTestCore.dylib", "DaBinTestCore.swiftmodule")}}
            perf.save(cache / "module-ready.json", value)
            with patch.object(perf, "hashes", return_value={}):
                self.assertEqual(perf.module_receipt(cache)["receipt"]["inputs"]["compileDefinitions"], [])
                value["inputs"]["compileDefinitions"] = ["DABIN_DIRECT_UPDATES"]
                perf.save(cache / "module-ready.json", value)
                with self.assertRaisesRegex(ValueError, "definitions"):
                    perf.module_receipt(cache)
                value["inputs"]["compileDefinitions"] = []
                perf.save(cache / "module-ready.json", value)
                (cache / "DaBinTestCore.swiftmodule").write_bytes(b"tampered")
                with self.assertRaisesRegex(ValueError, "output hashes"):
                    perf.module_receipt(cache)

    def test_missing_hardware_is_not_reference(self):
        self.assertFalse(perf.reference_matches({}, self.config["reference"]))

    def test_wrong_os_and_display_are_not_reference(self):
        for key, value in [("macOS", "26.6.2"), ("displayCount", 2), ("architecture", "x86_64")]:
            with self.subTest(key=key):
                host = {**self.report["host"], key: value}
                self.assertFalse(perf.reference_matches(host, self.config["reference"]))

    def test_fixed_strict_zoom_policy(self):
        self.assertEqual(self.config["unchangedRequiredGates"], {
            "inputToLayoutP95MaximumMilliseconds": 50, "steadyZoomTimerP95MaximumMilliseconds": 33,
            "zoomDurationSeconds": 600})

    def test_launch_policy_is_explicitly_product_not_fixture(self):
        policy = self.config["productLaunch"]
        self.assertEqual((policy["warmProcessSamples"], policy["warmProcessP95MaximumMilliseconds"]), (20, 2000))
        self.assertEqual((policy["coldRebootSamples"], policy["coldRebootMaximumMilliseconds"]), (5, 3000))
        self.assertEqual(policy["status"], "NOT_VERIFIED")

    def test_nearest_rank_p95_and_invalid_samples(self):
        self.assertEqual(perf.percentile(list(range(1, 21))), 19)
        for values in [[], [float("nan")], [float("inf")], [-1], [True], ["2"]]:
            with self.subTest(values=values), self.assertRaises(ValueError):
                perf.percentile(values)

    def test_cpu_is_one_core_not_divided_by_host_core_count(self):
        values = [sample(index, cpu_rate=0.2) for index in range(121)]
        self.assertAlmostEqual(perf.idle_metrics(values, 120)["cpu"], 20)

    def test_budget_boundary_pass_then_negative_control_fails(self):
        searches = self.report["fixtures"][0]["measurement"]["searches"]
        for item in searches:
            item["coldMilliseconds"] = 100
        self.assertTrue(self.evaluate()["observedFixtureBudgetsPass"])
        for item in searches:
            item["coldMilliseconds"] = 100.001
        result = self.evaluate()
        self.assertEqual(result["status"], "FAIL")
        self.assertIn("5000 searchColdP95Milliseconds exceeded budget", result["failures"])

    def test_slow_launch_negative_control(self):
        for value in self.report["fixtures"][1]["launches"]:
            value["parentElapsedMilliseconds"] = 2500
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_idle_busy_cpu_negative_control(self):
        self.report["fixtures"][0]["measurement"]["finalIdle"] = [sample(i + 300, cpu_rate=0.02) for i in range(121)]
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_private_clipboard_phase_is_required(self):
        for missing in (None, {}, {"status": "error"}):
            with self.subTest(missing=missing):
                self.report["fixtures"][0]["measurement"]["privateClipboardIdle"] = missing
                self.assertEqual(self.evaluate()["status"], "FAIL")
        del self.report["fixtures"][0]["measurement"]["privateClipboardIdle"]
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_private_clipboard_absolute_cpu_boundary_and_failure(self):
        phase = self.report["fixtures"][0]["measurement"]["privateClipboardIdle"]
        for index, item in enumerate(phase["samples"]):
            item["cpuSeconds"] = index / 100
        self.assertEqual(self.evaluate()["fixtures"][0]["gates"]["privateClipboardIdleCPUPercentOneCore"]["status"], "PASS_ON_MEASURED_HOST")
        for index, item in enumerate(phase["samples"]):
            item["cpuSeconds"] = index * .01001
        self.assertIn("5000 privateClipboardIdleCPUPercentOneCore exceeded budget", self.evaluate()["failures"])

    def test_private_clipboard_does_not_change_original_metrics(self):
        item = self.report["fixtures"][0]
        before = perf.fixture_metrics(item, self.config)
        item["measurement"]["privateClipboardIdle"]["samples"] = [sample(i + 440, cpu_rate=.007, footprint=200_000_000) for i in range(121)]
        after = perf.fixture_metrics(item, self.config)
        for key in list(before):
            if key.startswith("privateClipboard"):
                before.pop(key); after.pop(key)
        self.assertEqual(before, after)

    def test_private_clipboard_separate_memory_limits(self):
        original = copy.deepcopy(self.report["fixtures"][0]["measurement"]["privateClipboardIdle"])
        for field, amount, metric in [("peakResidentBytes", 536870913, "privateClipboardPeakResidentBytes"),
                                     ("footprintBytes", 536870913, "privateClipboardPeakSampledFootprintBytes"),
                                     ("footprintBytes", 268435457, "privateClipboardSettledFootprintBytes")]:
            with self.subTest(metric=metric):
                phase = copy.deepcopy(original)
                for item in phase["samples"]: item[field] = amount
                self.report["fixtures"][0]["measurement"]["privateClipboardIdle"] = phase
                result = self.evaluate()
                self.assertIn("5000 " + metric + " exceeded budget", result["failures"])
                self.assertEqual(result["fixtures"][0]["gates"]["settledFootprintBytes"]["status"], "PASS_ON_MEASURED_HOST")
        phase = copy.deepcopy(original)
        for item in phase["samples"]:
            item["peakResidentBytes"] = 536870912; item["footprintBytes"] = 268435456
        self.report["fixtures"][0]["measurement"]["privateClipboardIdle"] = phase
        self.assertTrue(self.evaluate()["observedFixtureBudgetsPass"])

    def test_private_clipboard_memory_omission_nonfinite_rejected(self):
        original = copy.deepcopy(self.report["fixtures"][0]["measurement"]["privateClipboardIdle"])
        for field in ("residentBytes", "peakResidentBytes", "footprintBytes"):
            for value in (None, float("nan"), float("inf"), 0):
                with self.subTest(field=field, value=value):
                    phase = copy.deepcopy(original)
                    if value is None: del phase["samples"][40][field]
                    else: phase["samples"][40][field] = value
                    self.report["fixtures"][0]["measurement"]["privateClipboardIdle"] = phase
                    self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_private_clipboard_mutations_fail_closed(self):
        original = copy.deepcopy(self.report["fixtures"][0]["measurement"]["privateClipboardIdle"])
        for key in ("preferenceMutations", "metadataSaveCount", "captureCallbacks", "serviceErrors"):
            for value in (1, -1, False, "0"):
                with self.subTest(key=key, value=value):
                    phase = copy.deepcopy(original); phase[key] = value
                    self.report["fixtures"][0]["measurement"]["privateClipboardIdle"] = phase
                    self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_private_clipboard_isolation_proofs_cannot_be_omitted(self):
        original = copy.deepcopy(self.report["fixtures"][0]["measurement"]["privateClipboardIdle"])
        for key in ("privatePasteboard", "stableChangeCount", "screenshotsEnabled", "coordinatorAutoCaptureEnabled",
                    "metadataUnchanged", "shutdownVerified", "preferenceCounterCalibrated", "records", "scope", "activationEvents"):
            with self.subTest(key=key):
                phase = copy.deepcopy(original); del phase[key]
                self.report["fixtures"][0]["measurement"]["privateClipboardIdle"] = phase
                self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_private_clipboard_no_timer_or_burst_only_cannot_pass(self):
        original = copy.deepcopy(self.report["fixtures"][0]["measurement"]["privateClipboardIdle"])
        for counts in ([0] * 121, [0] + [342] * 120, [False] * 121, [0], "342", [i for i in range(121)]):
            with self.subTest(counts=str(counts)[:25]):
                phase = copy.deepcopy(original); phase["providerCallsBySample"] = counts
                self.report["fixtures"][0]["measurement"]["privateClipboardIdle"] = phase
                self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_private_clipboard_cadence_and_cooldown_cannot_change(self):
        original = copy.deepcopy(self.report["fixtures"][0]["measurement"]["privateClipboardIdle"])
        for key, value in (("pollIntervalSeconds", 60), ("cooldownSeconds", 19), ("pollIntervalSeconds", True)):
            with self.subTest(key=key, value=value):
                phase = copy.deepcopy(original); phase[key] = value
                self.report["fixtures"][0]["measurement"]["privateClipboardIdle"] = phase
                self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_private_clipboard_invalid_samples_fail_closed(self):
        original = copy.deepcopy(self.report["fixtures"][0]["measurement"]["privateClipboardIdle"])
        bad = [None, [], [None] * 121, original["samples"][:-1], [sample(i + 300) for i in range(121)]]
        for key, value in (("thermalState", 1), ("cpuSeconds", -1), ("monotonicSeconds", 1), ("lowPowerMode", True)):
            values = copy.deepcopy(original["samples"]); values[60][key] = value; bad.append(values)
        for values in bad:
            with self.subTest(values=str(values)[:35]):
                phase = copy.deepcopy(original); phase["samples"] = values
                self.report["fixtures"][0]["measurement"]["privateClipboardIdle"] = phase
                self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_private_clipboard_full_integration_remains_unverified(self):
        self.assertEqual(self.config["privateClipboardIdle"]["seconds"], 120)
        self.assertEqual(self.config["privateClipboardIdle"]["cooldownSeconds"], 20)
        self.assertEqual(self.config["budgets"]["privateClipboardIdleCPUPercentOneCore"]["maximum"], 1)
        self.assertTrue(any("Full enabled Auto Capture" in text for text in self.evaluate()["requiredUnverifiedCoverage"]))

    def test_retained_memory_negative_control(self):
        self.report["fixtures"][0]["measurement"]["finalIdle"] = [sample(i + 300, footprint=200_000_000) for i in range(121)]
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_peak_memory_negative_control(self):
        self.report["fixtures"][0]["measurement"]["samples"][0]["peakResidentBytes"] = 600 * 1024 ** 2
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_missing_fixture_cannot_pass(self):
        self.report["fixtures"].pop()
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_duplicate_fixture_cannot_pass(self):
        self.report["fixtures"][1] = copy.deepcopy(self.report["fixtures"][0])
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_missing_completion_cannot_pass(self):
        del self.report["fixtures"][0]["measurement"]["event"]
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_nonzero_child_or_partial_campaign_cannot_pass(self):
        self.report["status"] = "error"
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_omitted_completion_receipts_cannot_pass(self):
        del self.report["completionReceiptCount"]
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_omitted_launch_cannot_pass(self):
        self.report["fixtures"][0]["launches"].pop()
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_wrong_search_results_cannot_pass(self):
        self.report["fixtures"][0]["measurement"]["searches"][0]["matches"] -= 1
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_reused_query_is_not_cold_sample(self):
        queries = self.report["fixtures"][0]["measurement"]["searches"]
        queries[1]["query"] = queries[0]["query"]
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_unverified_exact_ids_cannot_pass(self):
        self.report["fixtures"][0]["measurement"]["searches"][0]["exactUUIDSetVerified"] = False
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_missing_memory_counter_is_not_zero(self):
        self.report["fixtures"][0]["measurement"]["samples"][0]["footprintBytes"] = 0
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_hot_or_low_power_window_is_invalid(self):
        for change in [{"thermalState": 1}, {"lowPowerMode": True}]:
            with self.subTest(change=change):
                values = [sample(index) for index in range(121)]
                values[5].update(change)
                with self.assertRaises(ValueError):
                    perf.idle_metrics(values, 120)

    def test_cpu_counter_reversal_and_sleep_gap_rejected(self):
        for key, value in [("cpuSeconds", 0), ("monotonicSeconds", 1100)]:
            with self.subTest(key=key):
                values = [sample(index) for index in range(121)]
                values[50][key] = value
                with self.assertRaises(ValueError):
                    perf.idle_metrics(values, 120)

    def test_short_idle_rejected(self):
        with self.assertRaises(ValueError):
            perf.idle_metrics([sample(index) for index in range(120)], 120)

    def test_changed_sources_or_policy_cannot_pass(self):
        for key in ("configSHA256", "inputsUnchanged"):
            with self.subTest(key=key):
                report = copy.deepcopy(self.report)
                report[key] = False
                self.assertEqual(perf.evaluate(report, self.config)["status"], "FAIL")
        self.report["prepared"]["inputs"]["Sources/DaBin/DaBinMain.swift"] = "0" * 64
        self.assertEqual(self.evaluate()["status"], "FAIL")

    def test_json_nonfinite_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "bad.json"
            path.write_text('{"value": NaN}')
            with self.assertRaises(ValueError):
                perf.load(path)

    def test_output_directory_must_be_new(self):
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaises(FileExistsError):
                perf.owned_directory(directory)

    def test_symlink_archive_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "synthetic").symlink_to(__file__)
            with self.assertRaises(ValueError):
                perf.tree_hashes(root)

    def test_each_launch_clone_has_identical_initial_bytes_and_preserves_seed(self):
        with tempfile.TemporaryDirectory() as directory:
            owner = Path(directory)
            seed = owner / "synthetic-5000"; seed.mkdir()
            (seed / "metadata.store").write_bytes(b"synthetic database")
            (seed / "metadata.store-wal").write_bytes(b"synthetic journal")
            expected = perf.tree_hashes(seed)
            first = perf.clone_synthetic(owner, 5000, "launch-0", expected)
            (first / "metadata.store-wal").write_bytes(b"legitimate private launch writes")
            second = perf.clone_synthetic(owner, 5000, "launch-1", expected)
            self.assertEqual(perf.tree_hashes(second), expected)
            self.assertEqual(perf.tree_hashes(seed), expected)
            (seed / "metadata.store").write_bytes(b"unexpected seed modification")
            with self.assertRaisesRegex(ValueError, "seed changed"):
                perf.clone_synthetic(owner, 5000, "launch-2", expected)

    def test_conditions_require_attestation(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "conditions.json"
            path.write_text(json.dumps({"operator": "QA"}))
            with self.assertRaises(ValueError):
                perf.conditions(path)

    def test_battery_energy_units(self):
        result = perf.battery_window(battery_samples(self.config, loss=100), self.config)
        self.assertAlmostEqual(result["watts"], 1.2)
        self.assertAlmostEqual(result["percentagePointsPerHour"], 2)

    def battery_windows(self, extra=10):
        result = []
        for index in range(3):
            for kind in (["baseline", "fixture"] if index % 2 == 0 else ["fixture", "baseline"]):
                result.append({"pair": index, "kind": kind, "samples": battery_samples(self.config, loss=100 + (extra if kind == "fixture" else 0))})
        return result

    def test_battery_valid_pair_estimate_is_only_measured_host(self):
        result = perf.evaluate_battery(self.battery_windows(), self.config)
        self.assertEqual(result["status"], "PASS_ON_MEASURED_HOST")
        self.assertGreaterEqual(result["upper95Watts"], result["meanIncrementalWatts"])

    def test_battery_excess_drain_negative_control(self):
        self.assertEqual(perf.evaluate_battery(self.battery_windows(extra=100), self.config)["status"], "FAIL")

    def test_battery_missing_pair_cannot_pass(self):
        with self.assertRaises(ValueError):
            perf.evaluate_battery(self.battery_windows()[:-1], self.config)

    def test_battery_wrong_order_cannot_pass(self):
        values = self.battery_windows()
        values[2], values[3] = values[3], values[2]
        with self.assertRaises(ValueError):
            perf.evaluate_battery(values, self.config)

    def test_battery_missing_or_invalid_telemetry_cannot_pass(self):
        changes = [{"capacityMilliampHours": None}, {"externalConnected": True}, {"charging": True},
            {"thermalState": 2}, {"lowPowerMode": True}, {"refreshRatesHertz": [0]},
            {"refreshRatesHertz": [120]}, {"displayCount": 2}, {"maxCapacityMilliampHours": 5100}]
        for change in changes:
            with self.subTest(change=change):
                values = battery_samples(self.config); values[5].update(change)
                with self.assertRaises(ValueError):
                    perf.battery_window(values, self.config)

    def test_battery_counter_reversal_gap_and_temperature_drift(self):
        for change in [{"capacityMilliampHours": 3600}, {"monotonicSeconds": 1150}, {"temperatureCelsius": 35}]:
            with self.subTest(change=change):
                values = battery_samples(self.config); values[5].update(change)
                with self.assertRaises(ValueError):
                    perf.battery_window(values, self.config)

    def test_no_discharge_is_unsupported_not_free_energy(self):
        with self.assertRaises(ValueError):
            perf.battery_window(battery_samples(self.config, loss=0), self.config)

    def test_battery_baseline_drift_rejected(self):
        values = self.battery_windows()
        values[3]["samples"] = battery_samples(self.config, loss=200)
        with self.assertRaises(ValueError):
            perf.evaluate_battery(values, self.config)

    def test_native_child_failure_and_missing_receipt_are_preserved(self):
        # Execute only the Python interpreter as a hostile stand-in for the
        # native child; prove an exit code cannot masquerade as completion.
        with tempfile.TemporaryDirectory() as directory:
            parent = Path(directory) / "new"
            owner, token = perf.owned_directory(parent)
            prepared = {"probe": sys.executable}
            with patch.object(perf, "verify_prepared"), patch.object(perf.subprocess, "Popen", wraps=subprocess.Popen) as popen:
                child = perf.Child(prepared, owner, token, "launch", 5000, {}, "failed")
                # Python with inherited empty stdin exits without a protocol
                # event. It cannot satisfy ready or complete.
                try:
                    with self.assertRaises(ValueError):
                        child.until("complete", 2)
                finally:
                    child.close()
                self.assertTrue(popen.called)
                receipt = perf.load(child.directory / "receipt.json")
                self.assertFalse(any(item.get("event") == "complete" for item in receipt["events"]))


if __name__ == "__main__":
    unittest.main(verbosity=2)
