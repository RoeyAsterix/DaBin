#!/usr/bin/env python3
"""Ad-hoc App Sandbox inheritance qualification using only copied fictional QA inputs."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import uuid

NATIVE = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("voice_builder", NATIVE / "scripts/build_voice_helper.py")
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--helper", required=True, type=Path)
    parser.add_argument("--models", required=True, type=Path)
    parser.add_argument("--audio", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--network-client", action="store_true", help="Use production network-client entitlement; default is stricter OS network denial")
    args = parser.parse_args()
    output = args.output.resolve(); output.mkdir(parents=True, exist_ok=False)
    # Documents can acquire Finder/file-provider metadata while signing. Use a
    # private temporary build root, as the canonical Store sandbox smoke does.
    fixture = Path(tempfile.mkdtemp(prefix="DaBinVoiceSandboxQA-", dir="/private/tmp"))
    app = fixture / "DaBin Voice Sandbox QA.app"
    binary = app / "Contents/MacOS/VoiceSandboxQA"
    resources = app / "Contents/Resources"
    helpers = app / "Contents/Helpers"
    for directory in (binary.parent, resources, helpers): directory.mkdir(parents=True)
    identifier = "com.dabin.qa.voice." + uuid.uuid4().hex
    if (Path.home() / "Library/Containers" / identifier).exists():
        raise RuntimeError("The unique fixture container must not exist yet")
    report = {"passed": False, "scope": "isolated ad-hoc App Sandbox host and inherited helper; not distribution-signing or microphone QA",
              "bundleIdentifier": identifier, "fixtureBundle": str(app), "modelWeightsCopiedOnlyForQA": True,
              "helperInputSHA256": hashlib.sha256(args.helper.read_bytes()).hexdigest()}

    def command(argv, leaf, timeout=180):
        with (output / leaf).open("w") as log:
            subprocess.run([str(value) for value in argv], stdout=log, stderr=subprocess.STDOUT,
                           check=True, timeout=timeout)

    try:
        builder.copy_without_metadata(args.helper, helpers / "DaBinVoiceHelper")
        for bundle in args.helper.parent.glob("*.bundle"):
            builder.stage_owned_tree(bundle, helpers / bundle.name)
        builder.stage_owned_tree(args.models, resources / "Models")
        builder.copy_without_metadata(args.audio, resources / "single-voice.m4a")
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": identifier, "CFBundleExecutable": binary.name,
            "CFBundleName": "DaBin Voice Sandbox QA", "CFBundlePackageType": "APPL",
            "CFBundleVersion": "1", "CFBundleShortVersionString": "0.0.1",
            "LSBackgroundOnly": True, "LSMinimumSystemVersion": "14.0"}))
        parent_entitlements = output / "Parent.entitlements"
        helper_entitlements = output / "Helper.entitlements"
        parent_values = {"com.apple.security.app-sandbox": True, "com.apple.security.device.audio-input": True}
        if args.network_client: parent_values["com.apple.security.network.client"] = True
        parent_entitlements.write_bytes(plistlib.dumps(parent_values))
        report["parentEntitlements"] = parent_values
        helper_entitlements.write_bytes(plistlib.dumps({"com.apple.security.app-sandbox": True,
            "com.apple.security.inherit": True}))
        command(["xcrun", "swiftc", "-swift-version", "5", "-target", "arm64-apple-macos14.0",
                 "-parse-as-library", "-warnings-as-errors", "-module-cache-path", output / "ModuleCache",
                 NATIVE / "Sources/DaBin/VoiceTranscriptionTypes.swift",
                 NATIVE / "Sources/DaBin/VoiceTranscriptionService.swift",
                 Path(__file__).with_name("VoiceInheritedSandboxProbe.swift"), "-o", binary], "compile.log")
        for bundle in helpers.glob("*.bundle"):
            command(["codesign", "--force", "--sign", "-", bundle], "sign-resource-" + bundle.name + ".log")
        command(["codesign", "--force", "--sign", "-", "--identifier", "com.dabin.qa.voice-helper",
                 "--entitlements", helper_entitlements, helpers / "DaBinVoiceHelper"], "sign-helper.log")
        command(["codesign", "--force", "--sign", "-", "--entitlements", parent_entitlements, app], "sign-parent.log")
        command(["codesign", "--verify", "--deep", "--strict", app], "verify.log")
        command(["codesign", "-d", "--entitlements", ":-", helpers / "DaBinVoiceHelper"], "helper-entitlements.log")
        command(["codesign", "-d", "--entitlements", ":-", app], "parent-entitlements.log")
        environment = {key: value for key, value in os.environ.items()
                       if not key.startswith(("DYLD_", "DABIN_")) and key != "APP_SANDBOX_CONTAINER_ID"}
        # Wrapping an App Sandbox parent in sandbox-exec traps during libsecinit
        # before main. A parent without network-client provides OS denial itself.
        argv = [str(binary)] + (["--network-client"] if args.network_client else [])
        with (output / "runtime.json").open("w") as stdout, (output / "runtime.stderr.log").open("w") as stderr:
            process = subprocess.run(argv, stdout=stdout, stderr=stderr, env=environment, timeout=240, check=False)
        report["exitCode"] = process.returncode
        report["runtime"] = json.loads((output / "runtime.json").read_text())
        report["passed"] = process.returncode == 0 and report["runtime"].get("passed") is True
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        report["error"] = str(error)
    (output / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(output / "report.json")
    return 0 if report["passed"] else 1


if __name__ == "__main__": raise SystemExit(main())
