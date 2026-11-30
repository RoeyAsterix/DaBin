#!/usr/bin/env python3
"""Opt-in complete Swift concurrency audit; never suppress or baseline warnings.

This typechecks the main app's exact production source inventory, including @main,
in Swift 5 mode. It does not change shipping compiler settings, sign an app, run
the app or download dependencies. Every compiler diagnostic remains in the log;
warnings are errors, and a changing input invalidates the result.
"""
import argparse
import datetime
import hashlib
import json
from pathlib import Path
import re
import subprocess
import time

from project_inventory import ROOT, TARGET, decoder_inputs, fingerprint
from run_qa import compilation_conditions, stop_owned_process_group
from check_architecture import inspect as inspect_architecture


DIAGNOSTIC_HEADER = re.compile(
    r"^(?:(?P<location>[^:\r\n|]+)(?::(?P<sourceLine>\d+)(?::(?P<sourceColumn>\d+))?)?:[ \t]*)?"
    r"(?P<severity>warning|error):[ \t]*(?P<message>.*)$")


def compiler_diagnostics(log):
    """Read standard compiler header lines, not warning words in source excerpts."""
    result = []
    for number, raw in enumerate(log.splitlines(), 1):
        line = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", raw)
        match = DIAGNOSTIC_HEADER.fullmatch(line)
        if match is None:
            continue
        location = match.group("location")
        if location is not None:
            location = location.strip()
            # Locations are paths, generated-source names or tool/module tokens.
            # Source gutters, assignments and explanatory prose are not headers.
            if re.search(r'[="{}();|]', location):
                continue
            if not ("/" in location or re.fullmatch(r"<[^>]+>", location)
                    or re.fullmatch(r"[\w.+-]+", location) or match.group("sourceLine") is not None):
                continue
        result.append({"severity": match.group("severity"), "message": match.group("message"),
                       "location": location, "sourceLine": int(match.group("sourceLine")) if match.group("sourceLine") else None,
                       "sourceColumn": int(match.group("sourceColumn")) if match.group("sourceColumn") else None,
                       "logLine": number})
    return result


def input_snapshot(root):
    paths = sorted((root / "Sources/DaBin").glob("*.swift"))
    paths += decoder_inputs(root)
    paths += [root / "scripts" / name for name in (
        "audit_concurrency.py", "project_inventory.py", "run_qa.py",
        "check_architecture.py", "swift_source_scan.py")]
    result = {}
    for path in paths:
        try:
            result[str(path.relative_to(root))] = hashlib.sha256(path.read_bytes()).hexdigest()
        except OSError as error:
            result[str(path.relative_to(root))] = "UNREADABLE:" + type(error).__name__
    return result


def command(root, output, distribution, configuration):
    definitions = compilation_conditions(distribution, configuration)
    flags = [flag for value in definitions for flag in ("-D", value)]
    production = sorted((root / "Sources/DaBin").glob("*.swift"))
    return ["xcrun", "swiftc", "-swift-version", "5", "-target", TARGET,
            "-strict-concurrency=complete", "-warn-concurrency", "-warnings-as-errors",
            "-module-cache-path", str(output / "ModuleCache"),
            "-I", str(root / "ThirdParty/Zstandard/include"),
            "-framework", "AVKit", *flags, "-parse-as-library", "-typecheck",
            "-module-name", "DaBinConcurrencyAudit", *map(str, production)]


def capture(arguments):
    try:
        return subprocess.check_output(arguments, text=True, stderr=subprocess.STDOUT).strip()
    except (OSError, subprocess.CalledProcessError) as error:
        return {"error": str(error)}


def run(root, output, distribution, configuration, timeout):
    output.mkdir(parents=False, exist_ok=False)
    (output / "ModuleCache").mkdir()
    before = input_snapshot(root)
    architecture = inspect_architecture(root)
    architecture_path = output / "architecture.json"
    architecture_path.write_text(json.dumps(architecture, indent=2) + "\n")
    arguments = command(root, output, distribution, configuration)
    report = {"schemaVersion": 1, "startedAtUTC": datetime.datetime.now(datetime.timezone.utc).isoformat(),
              "status": "running", "distribution": distribution, "configuration": configuration,
              "target": TARGET, "languageMode": "Swift 5", "strictConcurrency": "complete",
              "warningsAreErrors": True, "warningExemptions": [], "timeoutSeconds": timeout,
              "scope": "Full main-app source typecheck including its entry point; no link, execution, speech-helper dependency build or shipping settings change",
              "command": arguments, "compiler": capture(["xcrun", "swiftc", "--version"]),
              "sdkVersion": capture(["xcrun", "--sdk", "macosx", "--show-sdk-version"]),
              "inputs": before, "sourceFingerprint": fingerprint(before),
              "architectureGuard": {"status": architecture["status"], "report": str(architecture_path),
                                    "sourceFingerprint": architecture["sourceFingerprint"],
                                    "findings": architecture["findings"]},
              "log": str(output / "compiler.log")}
    path = output / "report.json"

    def save():
        path.write_text(json.dumps(report, indent=2) + "\n")

    save()
    started, process = time.monotonic(), None
    try:
        with (output / "compiler.log").open("x") as stream:
            if architecture["status"] != "passed":
                report.update(status="blocked_by_architecture_failure", exitCode=None)
                stream.write("Compiler not started: architecture ownership contract failed. See architecture.json.\n")
            else:
                process = subprocess.Popen(arguments, cwd=root, stdout=stream,
                                           stderr=subprocess.STDOUT, start_new_session=True)
                try:
                    report["exitCode"] = process.wait(timeout=timeout)
                    report["status"] = "passed" if report["exitCode"] == 0 else "failed"
                except subprocess.TimeoutExpired:
                    cleanup = stop_owned_process_group(process)
                    report.update(status="timed_out", exitCode=process.returncode, timeoutCleanup=cleanup)
    except OSError as error:
        report.update(status="launch_failed", error=str(error))
    except BaseException:
        if process is not None and process.poll() is None:
            report["interruptionCleanup"] = stop_owned_process_group(process)
        report["status"] = "interrupted"
        raise
    finally:
        report["seconds"] = round(time.monotonic() - started, 3)
        try:
            log_bytes = (output / "compiler.log").read_bytes()
            diagnostics = compiler_diagnostics(log_bytes.decode("utf-8", errors="replace"))
            report["compilerLogSHA256"] = hashlib.sha256(log_bytes).hexdigest()
            report["diagnostics"] = diagnostics
            report["diagnosticCounts"] = {kind: sum(x["severity"] == kind for x in diagnostics)
                                          for kind in ("warning", "error")}
            # Some SDK/preconcurrency warnings are not promoted by swiftc's
            # warnings-as-errors flag. The retained diagnostics are a second,
            # unconditional gate; a successful exit alone cannot certify them.
            if diagnostics and report["status"] == "passed":
                report["compilerStatusBeforeDiagnosticGate"] = "passed"
                report["status"] = "failed_diagnostics"
        except OSError as error:
            report.update(diagnosticsReadError=str(error), diagnosticCounts=None)
            if report["status"] == "passed":
                report["status"] = "invalidated_by_unreadable_diagnostics"
        after = input_snapshot(root)
        report["sourceChangedDuringRun"] = before != after
        if before != after:
            report["compilerStatusBeforeInvalidation"] = report["status"]
            report["status"] = "invalidated_by_source_changes"
            report["inputsAfter"] = after
        unreadable = [name for name, value in after.items() if value.startswith("UNREADABLE:")]
        if unreadable:
            report["unreadableInputs"] = unreadable
            if report["status"] == "passed":
                report["compilerStatusBeforeInvalidation"] = "passed"
                report["status"] = "invalidated_by_unreadable_inputs"
        if any(isinstance(report[key], dict) and "error" in report[key] for key in ("compiler", "sdkVersion")):
            if report["status"] == "passed":
                report["compilerStatusBeforeInvalidation"] = "passed"
                report["status"] = "invalidated_by_toolchain_metadata"
        report["finishedAtUTC"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
        save()
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--distribution", choices=["direct", "app-store"], default="direct")
    parser.add_argument("--configuration", choices=["Release", "Debug"], default="Release")
    parser.add_argument("--output", type=Path, required=True, help="New result directory in an existing parent")
    parser.add_argument("--timeout", type=int, default=600)
    parser.add_argument("--plan-only", action="store_true", help="Print exact compiler arguments without creating files or starting the compiler")
    args = parser.parse_args()
    if args.timeout <= 0:
        parser.error("--timeout must be positive")
    output = args.output.absolute()
    if args.plan_only:
        print(json.dumps(command(ROOT, output, args.distribution, args.configuration), indent=2))
        return 0
    report = run(ROOT, output, args.distribution, args.configuration, args.timeout)
    print(f"Strict concurrency {report['status']}; retained report: {output / 'report.json'}")
    return 0 if report["status"] == "passed" else 1


if __name__ == "__main__":
    raise SystemExit(main())
