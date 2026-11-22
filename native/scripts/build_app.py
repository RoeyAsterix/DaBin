#!/usr/bin/env python3
"""Build a standalone local Apple Silicon app; no account or upload operations."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
from project_inventory import ROOT, TARGET, sources, resources, build_inventory, fingerprint, decoder_compile_command
from run_qa import input_snapshot, compilation_conditions
from stage_voice_helper import stage_voice_helper

SEARCH_INPUT_SUITE = "SearchInputTests"

def run(arguments, **kwargs):
    return subprocess.run([str(item) for item in arguments], check=True, **kwargs)

def output(arguments):
    return subprocess.check_output(arguments, text=True).strip()


def validate_search_input_report(report, configuration, expected_inputs):
    """Accept only completed native typing QA for this exact build's inputs."""
    if not isinstance(report, dict):
        raise ValueError("Search input QA did not return an object report")
    required = {
        "schemaVersion": 1, "status": "passed", "coverage": "selected_suites",
        "configuration": configuration, "target": TARGET, "distribution": "direct",
        "compileDefinitions": compilation_conditions("direct", configuration),
        "sourceChangedDuringRun": False, "inputs": expected_inputs,
        "sourceFingerprint": fingerprint(expected_inputs), "passedSuites": 1, "failedSuites": 0,
    }
    for key, value in required.items():
        if report.get(key) != value or type(report.get(key)) is not type(value):
            raise ValueError(f"Search input QA has an invalid {key}")
    module = report.get("productionModule")
    if not isinstance(module, dict) or module.get("status") != "passed":
        raise ValueError("Search input QA did not compile the production module")
    suites = report.get("suites")
    if not isinstance(suites, list) or any(not isinstance(suite, dict) for suite in suites):
        raise ValueError("Search input QA has no valid suite results")
    requested = [suite for suite in suites if suite.get("status") != "not_requested"]
    if len(requested) != 1 or requested[0].get("name") != SEARCH_INPUT_SUITE:
        raise ValueError("Search input QA must run exactly the required typing suite")
    suite = requested[0]
    compiled = suite.get("compile")
    if (suite.get("status") != "passed" or suite.get("exitCode") != 0
            or type(suite.get("exitCode")) is not int
            or not isinstance(compiled, dict) or compiled.get("status") != "passed"
            or suite.get("requiresWindowFocus") is not True
            or suite.get("completionVerified") is not True):
        raise ValueError("Search input QA did not finish its native typing and cleanup checks")


def run_search_input_gate(configuration):
    """Run the canonical isolated keyboard test before creating a local app."""
    expected_inputs = input_snapshot([SEARCH_INPUT_SUITE])
    print("Checking native Search input before the local build (an unlocked macOS GUI session is required)…", flush=True)
    with tempfile.TemporaryDirectory(prefix="dabin-build-search-qa-") as temporary:
        report_path = Path(temporary) / "report.json"
        run([sys.executable, ROOT / "scripts/run_qa.py", "--only", SEARCH_INPUT_SUITE,
             "--configuration", configuration, "--distribution", "direct", "--report-output", report_path])
        try:
            payload = report_path.read_bytes()
            report = json.loads(payload)
        except (OSError, ValueError) as error:
            raise ValueError("Search input QA did not produce this invocation's completion report") from error
    validate_search_input_report(report, configuration, expected_inputs)
    if input_snapshot([SEARCH_INPUT_SUITE]) != expected_inputs:
        raise ValueError("Search input QA inputs changed before the build; rerun after edits finish")
    return expected_inputs, {
        "status": "passed", "suite": SEARCH_INPUT_SUITE, "configuration": configuration,
        "sourceFingerprint": report["sourceFingerprint"],
        "reportSHA256": hashlib.sha256(payload).hexdigest(),
        "startedAtUTC": report["startedAtUTC"], "finishedAtUTC": report["finishedAtUTC"],
        "completionVerified": True,
    }

def copy_permissions(source, destination):
    shutil.copyfile(source, destination)
    shutil.copymode(source, destination)

def copy_tree_without_metadata(source, destination):
    """Copy owned bundle bytes/modes, without Finder metadata or dereferencing links."""
    source, destination = Path(source), Path(destination)
    if source.is_symlink():
        raise ValueError(f"Refusing to copy symlink: {source}")
    destination.mkdir()
    for entry in sorted(source.iterdir()):
        if entry.is_symlink():
            raise ValueError(f"Refusing to copy symlink: {entry}")
        target = destination / entry.name
        if entry.is_dir():
            copy_tree_without_metadata(entry, target)
        elif entry.is_file():
            copy_permissions(entry, target)
        else:
            raise ValueError(f"Refusing unsupported bundle entry: {entry}")
    shutil.copymode(source, destination)


def build_update_helper(app, sdk, identity, version, build_number):
    helper = app / "Contents/Helpers/DaBin Update.app"
    executable = helper / "Contents/MacOS/DaBinUpdate"
    resources = helper / "Contents/Resources"
    executable.parent.mkdir(parents=True)
    resources.mkdir()
    run(["xcrun", "swiftc", "-swift-version", "5", "-target", TARGET, "-sdk", sdk,
         "-warnings-as-errors", "-O", "-whole-module-optimization", "-parse-as-library",
         ROOT / "Sources/DaBin/UpdateHandoff.swift", ROOT / "Sources/DaBin/UpdateArchiveValidator.swift",
         ROOT / "UpdateTools/DaBinUpdater.swift", "-o", executable])
    helper_info = {
        "CFBundleIdentifier": "com.dabin.mac.updater.local",
        "CFBundleName": "DaBin Update",
        "CFBundleDisplayName": "DaBin Update",
        "CFBundleExecutable": "DaBinUpdate",
        "CFBundleIconFile": "AppIcon",
        "CFBundlePackageType": "APPL",
        "CFBundleVersion": build_number,
        "CFBundleShortVersionString": version,
        "NSPrincipalClass": "NSApplication",
        "LSMinimumSystemVersion": "14.0",
        "NSHighResolutionCapable": True,
        "NSHumanReadableCopyright": "© 2026 DaBin",
        "CFBundleDocumentTypes": [{
            "CFBundleTypeName": "DaBin Verified Update Request",
            "CFBundleTypeRole": "Viewer",
            "LSHandlerRank": "Owner",
            "LSItemContentTypes": ["com.dabin.update-request"],
        }],
        "UTExportedTypeDeclarations": [{
            "UTTypeIdentifier": "com.dabin.update-request",
            "UTTypeDescription": "DaBin Verified Update Request",
            "UTTypeConformsTo": ["public.json"],
            "UTTypeTagSpecification": {
                "public.filename-extension": ["dabinupdate"],
                "public.mime-type": ["application/vnd.dabin.update+json"],
            },
        }],
    }
    (helper / "Contents/Info.plist").write_bytes(plistlib.dumps(helper_info))
    copy_permissions(ROOT / "Resources/AppIcon.icns", resources / "AppIcon.icns")
    arguments = ["codesign", "--force", "--sign", identity]
    if identity != "-":
        arguments += ["--options", "runtime", "--timestamp"]
    run([*arguments, helper])
    run(["codesign", "--verify", "--deep", "--strict", helper])
    return helper


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--configuration", choices=["Release", "Debug"], default="Release")
    parser.add_argument("--debug", action="store_true", help="Shortcut for --configuration Debug")
    parser.add_argument("--local-bubble-theme", action="store_true",
                        help="Enable the optional Bubble workspace style in this local app")
    parser.add_argument("--local-build-number", type=int, metavar="NUMBER",
                        help="Set the build number for this local app and its updater")
    args = parser.parse_args()
    if args.local_build_number is not None and args.local_build_number < 1:
        parser.error("--local-build-number must be positive")
    configuration = "Debug" if args.debug else args.configuration
    os.chdir(ROOT)
    search_qa_inputs, search_qa_receipt = run_search_input_gate(configuration)
    inventory = build_inventory()
    source_hash = fingerprint(inventory)
    build = ROOT / "build"
    build.mkdir(exist_ok=True)
    (build / "ModuleCache").mkdir(exist_ok=True)
    sdk = output(["xcrun", "--sdk", "macosx", "--show-sdk-path"])
    compiler_version = output(["xcrun", "swiftc", "--version"])
    flags = ["-O", "-whole-module-optimization"] if configuration == "Release" else ["-Onone", "-D", "DEBUG"]
    with tempfile.TemporaryDirectory(prefix="dabin-build-") as temporary:
        # macOS may return /var (a system alias). Canonicalize only our newly
        # owned root; helper staging still rejects symlinks inside the bundle.
        stage = Path(temporary).resolve()
        app = stage / "DaBin.app"
        executable = app / "Contents/MacOS/DaBin"
        executable.parent.mkdir(parents=True)
        resource_directory = app / "Contents/Resources"
        resource_directory.mkdir()
        decoder_object = stage / "zstddeclib.o"
        run(decoder_compile_command(ROOT, decoder_object))
        run(["xcrun", "swiftc", "-swift-version", "5", "-target", TARGET,
             "-I", ROOT / "ThirdParty/Zstandard/include", decoder_object,
             "-module-cache-path", build / "ModuleCache", "-sdk", sdk,
             "-warnings-as-errors", "-g", "-D", "DABIN_DIRECT_UPDATES", *flags,
             "-parse-as-library", "-framework", "AVKit", *sources(), "-o", executable])
        symbols = stage / "DaBin.app.dSYM"
        incidental_symbols = executable.with_suffix(".dSYM")
        if incidental_symbols.exists():
            incidental_symbols.rename(symbols)
        else:
            run(["xcrun", "dsymutil", executable, "-o", symbols])
        info = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
        if args.local_build_number is not None:
            info["CFBundleVersion"] = str(args.local_build_number)
        if args.local_bubble_theme:
            info["DaBinLocalBubbleTheme"] = True
        info["DaBinBuildConfiguration"] = configuration
        info["DaBinSourceFingerprint"] = source_hash
        info["DaBinDistributionChannel"] = "github"
        info["DaBinUpdateManifestURL"] = "https://github.com/RoeyAsterix/DaBin/releases/latest/download/DaBin-update.json"
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        for resource in resources():
            copy_permissions(resource, resource_directory / resource.name)
        identity = os.environ.get("DABIN_SIGNING_IDENTITY", "-")
        helper = build_update_helper(app, sdk, identity, info["CFBundleShortVersionString"], info["CFBundleVersion"])
        voice_helper = stage_voice_helper(app, configuration, identity)
        sign_arguments = ["codesign", "--force", "--sign", identity]
        if identity != "-":
            sign_arguments += ["--options", "runtime", "--timestamp"]
        run([*sign_arguments, "--entitlements", ROOT / "Resources/DaBin.entitlements", app])
        run(["codesign", "--verify", "--deep", "--strict", app])
        if output(["lipo", "-archs", str(executable)]) != "arm64":
            raise SystemExit("Refusing to deliver a non-ARM64 local build")
        if inventory != build_inventory() or search_qa_inputs != input_snapshot([SEARCH_INPUT_SUITE]):
            raise SystemExit("Source changed during the build. Previous output preserved; rebuild after edits finish.")
        for name in ("DaBin.app", "DaBin.app.dSYM"):
            destination = build / name
            if destination.is_symlink():
                raise SystemExit(f"Refusing to replace symlink: {destination}")
            if destination.exists():
                if name == "DaBin.app" and plistlib.loads((destination / "Contents/Info.plist").read_bytes()).get("CFBundleIdentifier") != "com.dabin.mac":
                    raise SystemExit("Refusing to replace an unrelated application")
                shutil.rmtree(destination)
            copy_tree_without_metadata(stage / name, destination)
        # Finder can reattach metadata in synced Documents folders. Verify the
        # exact copied bytes outside that directory, without transferring xattrs.
        verified = stage / "Verified.app"
        copy_tree_without_metadata(build / "DaBin.app", verified)
        run(["codesign", "--verify", "--deep", "--strict", verified])
        receipt = {
            "localBubbleThemeEnabled": args.local_bubble_theme,
            "schemaVersion": 1, "builtAtUTC": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "configuration": configuration, "target": TARGET, "swiftVersion": compiler_version,
            "sdkVersion": output(["xcrun", "--sdk", "macosx", "--show-sdk-version"]),
            "version": info["CFBundleShortVersionString"], "buildNumber": info["CFBundleVersion"],
            "sourceFingerprint": source_hash, "inputs": inventory,
            "executableSHA256": hashlib.sha256(executable.read_bytes()).hexdigest(),
            "updaterExecutableSHA256": hashlib.sha256(
                (helper / "Contents/MacOS/DaBinUpdate").read_bytes()).hexdigest(),
            "voiceHelperExecutableSHA256": voice_helper["stagedSHA256"],
            "voiceHelperSDKRevision": voice_helper["sdkRevision"],
            "strictSignatureVerifiedOnCleanCopy": True,
            "distributionChannel": "github",
            "embeddedUpdateHelper": True,
            "appStoreApproved": False, "distributionValidated": False,
            "searchInputQA": search_qa_receipt,
        }
        (build / "build-receipt.json").write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n")
    print(f"Built {configuration} ARM64 app: {build / 'DaBin.app'}")
    print(f"Debug symbols remain outside the app: {build / 'DaBin.app.dSYM'}")
    print("Local signing is separate from App Store distribution validation.")

if __name__ == "__main__":
    main()
