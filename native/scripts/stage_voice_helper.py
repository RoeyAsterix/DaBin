#!/usr/bin/env python3
"""Embed the local speech tool consistently in standalone and Xcode builds.

The helper inherits its parent's sandbox. It receives only the two inheritance
entitlements, never debugger, microphone or network entitlements of its own.
No model download, recording, inference, account or upload is performed here.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess

from build_voice_helper import build_voice_helper, reject_symlinks

ROOT = Path(__file__).resolve().parents[1]
HELPER_ENTITLEMENTS = {
    "com.apple.security.app-sandbox": True,
    "com.apple.security.inherit": True,
}


def stage_voice_helper(app: Path, configuration="Release", identity="-", *, sign=True):
    app = Path(app)
    if app.is_symlink() or not app.is_dir() or app.suffix != ".app":
        raise ValueError("Voice helper destination must be an existing owned application bundle")
    destination = app / "Contents/Helpers"
    resources = app / "Contents/Resources"
    for path in (destination, resources):
        reject_symlinks(path)
    entitlements = ROOT / "Resources/DaBinVoiceHelper.entitlements"
    if plistlib.loads(entitlements.read_bytes()) != HELPER_ENTITLEMENTS:
        raise ValueError("The voice helper must have exactly the two sandbox inheritance entitlements")
    receipt = build_voice_helper(destination, configuration, resource_destination=resources)
    executable = destination / "DaBinVoiceHelper"
    if not executable.is_file() or executable.is_symlink():
        raise ValueError("Voice helper staging did not produce a regular executable")
    architecture = subprocess.check_output(["lipo", "-archs", str(executable)], text=True).strip()
    if architecture != "arm64":
        raise ValueError("The voice helper must contain only ARM64 code")
    if sign:
        if not identity:
            raise ValueError("No voice helper signing identity was supplied")
        command = ["codesign", "--force", "--sign", identity, "--identifier", "com.dabin.mac.voice-helper",
                   "--entitlements", str(entitlements)]
        if identity != "-":
            command += ["--options", "runtime", "--timestamp"]
        # SwiftPM resource bundles live beside the helper for Bundle.module.
        # macOS treats them as nested code at this bundle location even when
        # they contain no executable. Sign them without helper entitlements.
        for resource in sorted(destination.glob("*.bundle")):
            if resource.is_symlink() or not resource.is_dir():
                raise ValueError("Refusing an invalid helper resource bundle")
            resource_command = ["codesign", "--force", "--sign", identity]
            if identity != "-":
                resource_command += ["--options", "runtime", "--timestamp"]
            subprocess.run([*resource_command, str(resource)], check=True)
            subprocess.run(["codesign", "--verify", "--strict", str(resource)], check=True)
        subprocess.run([*command, str(executable)], check=True)
        subprocess.run(["codesign", "--verify", "--strict", str(executable)], check=True)
    receipt = {**receipt, "signed": sign, "architecture": architecture,
               "stagedSHA256": hashlib.sha256(executable.read_bytes()).hexdigest()}
    receipt_path = resources / "voice-helper-build.json"
    reject_symlinks(receipt_path)
    receipt_path.write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n")
    return receipt


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--configuration", choices=["Release", "Debug"], default="Release")
    parser.add_argument("--identity", default=None)
    parser.add_argument("--unsigned", action="store_true")
    args = parser.parse_args()
    sign = not args.unsigned and os.environ.get("CODE_SIGNING_ALLOWED") != "NO"
    identity = args.identity
    if identity is None:
        identity = os.environ.get("EXPANDED_CODE_SIGN_IDENTITY") or os.environ.get("DABIN_SIGNING_IDENTITY", "-")
    print(json.dumps(stage_voice_helper(args.app, args.configuration, identity, sign=sign), indent=2))


if __name__ == "__main__":
    main()
