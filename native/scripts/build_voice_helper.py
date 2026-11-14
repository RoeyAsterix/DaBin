#!/usr/bin/env python3
"""Build and stage the optional local speech helper; signing belongs to the app build.

Only public SDK build dependencies may be fetched here. Model weights are never
downloaded or bundled by a build; the running app offers explicit local setup.
"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

NATIVE = Path(__file__).resolve().parents[1]
PACKAGE = NATIVE / "VoiceTools"
EXPECTED_REVISION = "503b4bd1bbf7220882de39fe8ae6716aae4132da"


def reject_symlinks(path: Path) -> None:
    for component in [path, *path.parents]:
        if component.is_symlink():
            raise ValueError(f"Refusing a symlink in the helper destination: {component}")


def copy_without_metadata(source, destination):
    source, destination = Path(source), Path(destination)
    if source.is_symlink() or destination.is_symlink():
        raise ValueError("Helper staging does not follow file symlinks")
    if destination.exists():
        destination.unlink()
    shutil.copyfile(source, destination)
    shutil.copymode(source, destination)
    return str(destination)


def stage_owned_tree(source: Path, destination: Path) -> None:
    reject_symlinks(destination)
    if any(path.is_symlink() for path in source.rglob("*")):
        raise ValueError("Helper resources must not contain symlinks")
    if destination.exists():
        shutil.rmtree(destination)
    # copytree applies copystat to directories, which also transfers xattrs.
    # Create directories ourselves and preserve only their permission bits.
    destination.mkdir()
    shutil.copymode(source, destination)
    for item in source.rglob("*"):
        target = destination / item.relative_to(source)
        if item.is_dir():
            target.mkdir(exist_ok=True)
            shutil.copymode(item, target)
        else:
            copy_without_metadata(item, target)


def legacy_data_artifacts(destination: Path) -> list[Path]:
    """Recognize only our old data layout before migrating an incremental build.

    Never recursively remove an unrecognized file or follow a link. A changed
    legacy tree requires a clean build rather than risking unrelated contents.
    """
    licenses = destination / "VoiceLicenses"
    receipt = destination / "voice-helper-build.json"
    for path in (licenses, receipt):
        reject_symlinks(path)
    if licenses.exists():
        expected = PACKAGE / "Licenses"
        if not licenses.is_dir():
            raise ValueError("Legacy voice licenses are not an owned directory")
        for item in licenses.rglob("*"):
            source = expected / item.relative_to(licenses)
            if item.is_symlink() or source.is_symlink():
                raise ValueError("Refusing a symlink in legacy voice licenses")
            if item.is_dir() and source.is_dir():
                continue
            if not item.is_file() or not source.is_file() or item.read_bytes() != source.read_bytes():
                raise ValueError("Unrecognized legacy voice license contents; use a clean build")
    if receipt.exists():
        if not receipt.is_file():
            raise ValueError("Legacy voice receipt is not a regular file")
        try:
            value = json.loads(receipt.read_text())
            owned = (isinstance(value, dict) and value.get("sdkRevision") == EXPECTED_REVISION
                     and value.get("modelsBundled") is False
                     and Path(value.get("helper", "")).name == "DaBinVoiceHelper")
        except (ValueError, TypeError):
            owned = False
        if not owned:
            raise ValueError("Unrecognized legacy voice receipt; use a clean build")
    return [path for path in (licenses, receipt) if path.exists()]


def build_voice_helper(destination: Path, configuration: str = "Release", *,
                       resource_destination=None) -> dict:
    destination = Path(destination).absolute()
    resource_destination = (Path(resource_destination).absolute()
                            if resource_destination is not None else destination)
    reject_symlinks(destination)
    reject_symlinks(resource_destination)
    reject_symlinks(resource_destination / "VoiceLicenses")
    reject_symlinks(resource_destination / "voice-helper-build.json")
    if resource_destination != destination and (resource_destination.is_relative_to(destination)
                                                or destination.is_relative_to(resource_destination)):
        raise ValueError("Separate helper and data destinations must not overlap")
    legacy = legacy_data_artifacts(destination) if resource_destination != destination else []
    if configuration not in {"Release", "Debug"}:
        raise ValueError("configuration must be Release or Debug")
    # One authored wire format; the generated copy is excluded from Git.
    protocol = NATIVE / "Sources/DaBin/VoiceTranscriptionTypes.swift"
    generated = PACKAGE / "Sources/DaBinVoiceHelper/VoiceTranscriptionTypes.swift"
    if not generated.exists() or generated.read_bytes() != protocol.read_bytes():
        generated.write_bytes(protocol.read_bytes())
    common = ["swift", "build", "--package-path", str(PACKAGE), "--configuration", configuration.lower()]
    subprocess.run([*common, "--product", "DaBinVoiceHelper", "--jobs", "4"], check=True, timeout=900)
    resolved = json.loads((PACKAGE / "Package.resolved").read_text())
    pins = resolved["pins"]
    if len(pins) != 1 or pins[0]["state"]["revision"] != EXPECTED_REVISION:
        raise RuntimeError("Unexpected speech SDK revision; refusing to stage helper")
    binary_dir = Path(subprocess.check_output([*common, "--show-bin-path"], text=True).strip())
    binary = binary_dir / "DaBinVoiceHelper"
    if not binary.is_file():
        raise RuntimeError("Speech helper build produced no executable")
    destination.mkdir(parents=True, exist_ok=True)
    resource_destination.mkdir(parents=True, exist_ok=True)
    copy_without_metadata(binary, destination / binary.name)
    (destination / binary.name).chmod(0o755)
    # SwiftPM looks beside the command-line executable or in the app Resources.
    for resource in binary_dir.glob("*.bundle"):
        stage_owned_tree(resource, destination / resource.name)
    stage_owned_tree(PACKAGE / "Licenses", resource_destination / "VoiceLicenses")
    receipt = {"helper": str(destination / binary.name), "sdkRevision": EXPECTED_REVISION,
        "configuration": configuration, "sha256": hashlib.sha256(binary.read_bytes()).hexdigest(),
        "modelsBundled": False, "protocolSHA256": hashlib.sha256(protocol.read_bytes()).hexdigest()}
    receipt_path = resource_destination / "voice-helper-build.json"
    reject_symlinks(receipt_path)
    receipt_path.write_text(json.dumps(receipt, indent=2) + "\n")
    # Remove only recognized artifacts after their replacements are complete.
    # Contents/Helpers is a nested-code directory, so loose data cannot remain.
    for path in legacy:
        if path.is_dir():
            shutil.rmtree(path)
        else:
            path.unlink()
    return receipt


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--destination", type=Path, default=NATIVE / "build/voice-helper")
    parser.add_argument("--configuration", choices=["Release", "Debug"], default="Release")
    parser.add_argument("--resource-destination", type=Path,
                        help="Optional data directory; defaults beside the standalone helper")
    arguments = parser.parse_args()
    print(json.dumps(build_voice_helper(arguments.destination, arguments.configuration,
                                       resource_destination=arguments.resource_destination), indent=2))
