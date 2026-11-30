#!/usr/bin/env python3
"""Compile an isolated render entry point with the current production dependencies.

Shell render workflows retain their own resources and runtime behavior. This
helper only builds the selected native fixture; it never signs or launches it.
"""
import argparse
from pathlib import Path
import subprocess
import tempfile

from project_inventory import ROOT, TARGET, decoder_compile_command, sources


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--direct-updates", action="store_true")
    args = parser.parse_args()
    source = (ROOT / args.source).resolve(strict=True)
    output = (ROOT / args.output).absolute()
    build = ROOT / "build"
    (build / "tests").mkdir(parents=True, exist_ok=True)
    (build / "ModuleCache").mkdir(exist_ok=True)
    output.parent.mkdir(parents=True, exist_ok=True)
    definitions = ["-D", "DABIN_DIRECT_UPDATES"] if args.direct_updates else []
    # Build a fresh decoder object per invocation; no stale object or parallel
    # renderer can silently replace the exact dependency being linked.
    with tempfile.TemporaryDirectory(prefix="render-decoder-", dir=build / "tests") as temporary:
        decoder = Path(temporary) / "zstddeclib.o"
        commands = [decoder_compile_command(ROOT, decoder),
                    ["xcrun", "swiftc", "-swift-version", "5", "-O", "-whole-module-optimization",
                     "-target", TARGET, "-warnings-as-errors", *definitions,
                     "-module-cache-path", build / "ModuleCache", "-parse-as-library",
                     "-I", ROOT / "ThirdParty/Zstandard/include", decoder,
                     "-framework", "AVKit", *sources(False), source, "-o", output]]
        for command in commands:
            subprocess.run([str(value) for value in command], cwd=ROOT, check=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
