#!/usr/bin/env python3
"""External, source-bound large media diagnostic. Default action only prints the plan."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import zipfile

ROOT = Path(__file__).resolve().parent
MARKER = "COMPLETE: LargeMediaProbe finished every phase and cleanup"


def sha(path):
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def matrix():
    result = []
    for extension in ("png", "jpg"):
        for pixels in (600, 1600, 8192):
            result.append({"id": f"decode-{extension}-{pixels}", "mode": "decode",
                           "file": f"large.{extension}", "args": [str(pixels)]})
        for width, height in ((380, 430), (760, 680), (1200, 900)):
            result.append({"id": f"view-{extension}-{width}", "mode": "view",
                           "file": f"large.{extension}", "args": [str(width), str(height)]})
    for extension in ("pdf", "docx"):
        for width, height in ((380, 430), (1200, 900)):
            result.append({"id": f"view-{extension}-{width}", "mode": "view",
                           "file": f"large.{extension}", "args": [str(width), str(height)]})
    result.append({"id": "view-rtf-760", "mode": "view", "file": "large.rtf", "args": ["760", "680"]})
    return result


def verify_module(native, module):
    receipt = json.loads((module / "module-ready.json").read_text())
    inputs = receipt["inputs"]
    required = {"configuration": "Release", "distribution": "direct",
                "target": "arm64-apple-macosx14.0", "compileDefinitions": ["DABIN_DIRECT_UPDATES"]}
    for key, value in required.items():
        if inputs.get(key) != value:
            raise ValueError(f"Module {key} does not match {value!r}")
    files = sorted(native.glob("Sources/DaBin/*.swift"))
    current = {str(p.relative_to(native)): sha(p) for p in files if p.name != "DaBinMain.swift"}
    if current != inputs.get("sources"):
        raise ValueError("Current native sources do not match compiled module")
    for key, path in (("runner", "scripts/run_qa.py"), ("inventory", "scripts/project_inventory.py")):
        if sha(native / path) != inputs.get(key):
            raise ValueError(f"Module {key} receipt is stale")
    outputs = receipt.get("outputs", {})
    for name in ("libDaBinTestCore.dylib", "DaBinTestCore.swiftmodule"):
        if outputs.get(name) != sha(module / name):
            raise ValueError(f"Module binary mismatch: {name}")
    return receipt


def capture(arguments, environment):
    # Match scripts/run_qa.py: the Swift driver writes part of --version to
    # stderr, so both streams belong to the compiled module fingerprint.
    try:
        return subprocess.check_output(arguments, env=environment, text=True,
                                       stderr=subprocess.STDOUT).strip()
    except (OSError, subprocess.CalledProcessError) as error:
        return str(error)


def operation(command, log, environment, timeout):
    started = time.monotonic()
    with log.open("w") as output:
        try:
            child = subprocess.run([str(p) for p in command], stdout=output, stderr=subprocess.STDOUT,
                                   env=environment, timeout=timeout, check=False)
            return {"returncode": child.returncode, "seconds": time.monotonic() - started}
        except subprocess.TimeoutExpired:
            return {"returncode": None, "seconds": time.monotonic() - started, "timedOut": True}


def make_docx(path):
    paragraphs = ["LARGE MEDIA DOCUMENT"] + [f"Document paragraph {i}: local synthetic preview, readable zoom content." for i in range(1, 151)]
    body = "".join(f'<w:p><w:r><w:t>{p}</w:t></w:r></w:p>' for p in paragraphs)
    document = '<?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>' + body + '<w:sectPr><w:pgSz w:w="12240" w:h="15840"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440"/></w:sectPr></w:body></w:document>'
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as output:
        output.writestr("[Content_Types].xml", '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>')
        output.writestr("_rels/.rels", '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>')
        output.writestr("word/document.xml", document)


def summarize(samples):
    phases = {}
    for row in samples:
        phases.setdefault(row["phase"], []).append(row)
    return {phase: {
        "sampleCount": len(rows),
        "durationSeconds": rows[-1]["monotonicSeconds"] - rows[0]["monotonicSeconds"],
        **{counter: {"start": rows[0][counter], "peak": max(row[counter] for row in rows), "settled": rows[-1][counter]}
           for counter in ("residentBytes", "footprintBytes")},
    } for phase, rows in phases.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--native", type=Path, default=ROOT.parent / "working/native")
    parser.add_argument("--module-dir", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--only", action="append", choices=[case["id"] for case in matrix()])
    parser.add_argument("--run", action="store_true", help="Compile and run; requires the root agent's native execution slot")
    args = parser.parse_args()
    selected = [case for case in matrix() if args.only is None or case["id"] in args.only]
    if not args.run:
        print(json.dumps({"status": "PLAN_ONLY", "cases": selected,
            "nativeExecuted": False, "requires": "Serial native slot after full QA; compile check remains unverified",
            "fixture": "10000x7500 PNG/JPEG, 20 vector PDF pages, 150-paragraph DOCX/RTF",
            "samples": "20ms own-process RSS and physical footprint; each case in a fresh process",
            "validation": "Fit corner colors and equal area, native-100 fine stripes, own-window magnify/pan, PDF text/page/native-scale, exact DOCX URL/native surface resize plus manual PNG inspection"}, indent=2))
        return 0
    if args.module_dir is None or args.output is None:
        parser.error("--run requires --module-dir and a fresh --output")
    native, module, output = args.native.resolve(), args.module_dir.resolve(), args.output.resolve()
    if output.exists():
        parser.error("Output already exists; choose a fresh path to preserve evidence")
    receipt = verify_module(native, module)
    environment = {k: v for k, v in os.environ.items()
                   if not k.startswith(("DABIN_", "DYLD_")) and k != "XCTestConfigurationFilePath"}
    for command, key in ((["xcrun", "swiftc", "--version"], "compiler"),
                         (["xcrun", "--sdk", "macosx", "--show-sdk-version"], "sdk")):
        actual = capture(command, environment)
        if actual != receipt["inputs"][key]:
            raise ValueError(f"Current {key} differs from module receipt")
    output.mkdir(parents=True)
    probe = ROOT / "LargeMediaProbe.swift"
    input_hashes = {"probe": sha(probe), "runner": sha(Path(__file__)),
                    "receipt": sha(module / "module-ready.json")}
    binary = output / "LargeMediaProbe"
    compiled = operation(["xcrun", "swiftc", "-swift-version", "5", "-target", receipt["inputs"]["target"],
        "-parse-as-library", "-O", "-whole-module-optimization", "-warnings-as-errors", "-D", "DABIN_DIRECT_UPDATES",
        "-module-cache-path", output / "module-cache", "-I", module, "-L", module, "-lDaBinTestCore",
        "-Xlinker", "-rpath", "-Xlinker", module, probe, "-o", binary], output / "compile.log", environment, 180)
    if compiled["returncode"] != 0:
        print(f"Compile failed: {output / 'compile.log'}")
        return 1
    input_hashes["binary"] = sha(binary)
    fixtures = output / "fixtures"
    generated = operation([binary, "generate", fixtures], output / "generate.log", environment, 180)
    if generated["returncode"] != 0 or "COMPLETE: generated synthetic media" not in (output / "generate.log").read_text().splitlines():
        print(f"Generation failed: {output / 'generate.log'}")
        return 1
    make_docx(fixtures / "large.docx")
    fixture_hashes = {p.name: sha(p) for p in sorted(fixtures.iterdir())}
    report = {"scope": "DIAGNOSTIC_ONLY", "sourceReceipt": receipt, "harness": input_hashes,
              "fixtureHashes": fixture_hashes, "selected": [c["id"] for c in selected], "cases": [],
              "manualRequired": "Inspect PDF/DOCX/RTF evidence. Quick Look helpers and GPU memory are not measured; this is not a production resource budget gate."}
    for case in selected:
        case_dir = output / case["id"]
        case_dir.mkdir()
        log = case_dir / "process.log"
        result = operation([binary, case["mode"], fixtures / case["file"], case_dir, *case["args"]], log, environment, 120)
        item = dict(case, **result)
        native_report = case_dir / "report.json"
        try:
            data = json.loads(native_report.read_text())
            item["native"] = data
            item["phases"] = summarize(data["samples"])
            item["passed"] = (result["returncode"] == 0 and data.get("passed") is True and
                              data.get("completed") is True and len(data.get("checks", [])) > 0 and
                              MARKER in log.read_text().splitlines())
        except (OSError, ValueError, KeyError) as error:
            item["passed"] = False
            item["error"] = str(error)
        report["cases"].append(item)
        print(f"{case['id']}: {'checks passed' if item['passed'] else 'FAILED'}", flush=True)
        (output / "report.json").write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    report["inputUnchanged"] = (fixture_hashes == {p.name: sha(p) for p in sorted(fixtures.iterdir())}
        and input_hashes["probe"] == sha(probe) and input_hashes["runner"] == sha(Path(__file__))
        and input_hashes["binary"] == sha(binary) and receipt == verify_module(native, module))
    report["automatedChecksPassed"] = report["inputUnchanged"] and all(c["passed"] for c in report["cases"])
    report["status"] = "AUTOMATED_CHECKS_PASSED_MANUAL_VISUAL_PENDING" if report["automatedChecksPassed"] else "FAILED"
    (output / "report.json").write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    print(f"Diagnostic {report['status']}: {output / 'report.json'}")
    return 0 if report["automatedChecksPassed"] else 1


if __name__ == "__main__":
    sys.exit(main())
