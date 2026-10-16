#!/usr/bin/env python3
"""Prepare or explicitly compile/run an isolated long-text model diagnostic."""
import argparse
import datetime as dt
import hashlib
import json
from pathlib import Path
import statistics
import subprocess
import sys


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def write(path, value):
    Path(path).write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--native", required=True)
    parser.add_argument("--core", required=True)
    parser.add_argument("--harness", type=Path, default=Path(__file__).resolve().parent.parent / "performance-harness",
                        help="External current-source performance harness; never a historical production checkout")
    parser.add_argument("--output", required=True)
    parser.add_argument("--compile-run", action="store_true", help="Requires the exclusive native measurement slot")
    args = parser.parse_args()
    native, core, output = map(lambda value: Path(value).resolve(), [args.native, args.core, args.output])
    harness = args.harness.resolve()
    sys.path.insert(0, str(harness))
    import release_performance as perf
    if Path(perf.__file__).resolve() != harness / "release_performance.py" or perf.ROOT.resolve() != native:
        raise ValueError("The diagnostic harness is bound to a different checkout")
    receipt = perf.module_receipt(core)
    inputs = perf.input_manifest()
    probe = Path(__file__).with_name("LongTextResourceProbe.swift").resolve()
    frozen = {"probe": digest(probe), "runner": digest(__file__)}
    output.mkdir(parents=True, exist_ok=False)
    binary = output / "LongTextResourceProbe"
    command = ["xcrun", "swiftc", "-swift-version", "5", "-target", receipt["receipt"]["inputs"]["target"],
        "-parse-as-library", "-O", "-whole-module-optimization", "-warnings-as-errors",
        "-module-cache-path", str(output / "module-cache"), "-I", str(core), "-L", str(core),
        "-lDaBinTestCore", "-Xlinker", "-rpath", "-Xlinker", str(core), str(probe), "-o", str(binary)]
    for definition in receipt["receipt"]["inputs"]["compileDefinitions"]:
        command.extend(["-D", definition])
    report = {"createdAtUTC": dt.datetime.now(dt.timezone.utc).isoformat(), "source": str(native),
        "scope": "production-domain-only-no-archive-or-UI", "module": receipt, "inputs": inputs,
        "probeSHA256": frozen["probe"], "runnerSHA256": frozen["runner"], "compileCommand": command,
        "status": "prepared-only", "nativeWorkPerformed": False}
    write(output / "report.json", report)
    if not args.compile_run:
        print(json.dumps({"status": report["status"], "report": str(output / "report.json")}))
        return 0
    try:
        if perf.command(["xcrun", "swiftc", "--version"]) != receipt["receipt"]["inputs"]["compiler"]:
            raise ValueError("Compiler changed")
        if perf.command(["xcrun", "--sdk", "macosx", "--show-sdk-version"]) != receipt["receipt"]["inputs"]["sdk"]:
            raise ValueError("SDK changed")
        report["nativeWorkPerformed"] = True
        with (output / "compile.log").open("w") as log:
            subprocess.run(command, check=True, stdout=log, stderr=subprocess.STDOUT, timeout=180)
        with (output / "events.jsonl").open("w") as events, (output / "stderr.log").open("w") as errors:
            subprocess.run([str(binary)], check=True, stdout=events, stderr=errors, timeout=300)
        if inputs != perf.input_manifest() or receipt != perf.module_receipt(core):
            raise ValueError("Production/core inputs changed")
        if frozen != {"probe": digest(probe), "runner": digest(__file__)}:
            raise ValueError("Diagnostic inputs changed")
        events = [json.loads(line) for line in (output / "events.jsonl").read_text().splitlines()]
        complete = [event for event in events if event.get("event") == "complete"]
        if len(complete) != 1 or not all(row["exactIDsVerified"] for row in complete[0]["queries"]):
            raise ValueError("Missing completion/search correctness")
        value = complete[0]
        # Preserve the historical workload exactly when the external runner is
        # rebound to a new core. A truncated or substituted corpus is not faster.
        expectedQueries = ["roadmapzeta", "folio017", "cafe", "מפתדרכים", "folio255", "budgetomega"]
        expectedCounts = [0, 1, 86, 86, 1, 0]
        if value.get("captureCount") != 256 or value.get("documentCount") != 192 or value.get("originalNoteCount") != 64:
            raise ValueError("Long-text fixture membership changed")
        if value.get("characterLengths") != [48_000, 80_000, 112_000, 144_000] or value.get("corpusUTF8Bytes") != 26_569_156:
            raise ValueError("Long-text corpus sizes changed")
        if value.get("corpusSHA256") != "3309156bce3a47c49449d27d07d076615efd651c2b9d2205af2574031dced837":
            raise ValueError("Long-text corpus fingerprint changed")
        rows = value.get("queries", [])
        if len(rows) != 18 or any(row.get("query") != expectedQueries[i % 6]
            or row.get("queryIndex") != i % 6 or row.get("round") != i // 6
            or row.get("matchCount") != expectedCounts[i % 6] or row.get("exactIDsVerified") is not True
            for i, row in enumerate(rows)):
            raise ValueError("Exact long-text query coverage changed")
        medians = {key: statistics.median(sample["footprintBytes"] for sample in value[key])
            for key in ["constructed", "firstSearchSettled", "repeatedSearchSettled", "released"]}
        report.update(status="complete", inputsUnchanged=True, binarySHA256=digest(binary), result=value,
            summary={"captureCount": value["captureCount"], "corpusUTF8Bytes": value["corpusUTF8Bytes"],
                "corpusSHA256": value["corpusSHA256"], "medianFootprintBytes": medians,
                "firstSearchFootprintGrowthBytes": medians["firstSearchSettled"] - medians["constructed"],
                "repeatedSearchFootprintGrowthBytes": medians["repeatedSearchSettled"] - medians["firstSearchSettled"],
                "peakResidentBytes": max(s["peakResidentBytes"] for s in value["samples"]),
                "peakSampledFootprintBytes": max(s["footprintBytes"] for s in value["samples"]),
                "queryCPUSeconds": sum(row["cpuSeconds"] for row in value["queries"]),
                "queryMilliseconds": [row["milliseconds"] for row in value["queries"]]})
    except Exception as error:
        report.update(status="failed", error=str(error), inputsUnchanged=False)
    report["finishedAtUTC"] = dt.datetime.now(dt.timezone.utc).isoformat()
    write(output / "report.json", report)
    print(json.dumps({"status": report["status"], "report": str(output / "report.json"), "summary": report.get("summary")}))
    return 0 if report["status"] == "complete" else 1


if __name__ == "__main__":
    raise SystemExit(main())
