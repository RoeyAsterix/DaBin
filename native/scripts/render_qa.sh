#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root"
mkdir -p build/tests build/ModuleCache build/qa/screenshots
python3 scripts/compile_render_fixture.py --source Tests/NativeRenderTests.swift \
  --output build/tests/NativeRenderTests --direct-updates
cp -X Resources/robot.svg build/tests/robot.svg
build/tests/NativeRenderTests build/qa/screenshots "$@"
