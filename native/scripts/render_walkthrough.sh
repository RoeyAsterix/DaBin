#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root"
mkdir -p build/tests build/ModuleCache build/qa/walkthrough
python3 scripts/compile_render_fixture.py --source Tests/WalkthroughRenderTests.swift \
  --output build/tests/WalkthroughRenderTests --direct-updates
cp -X Resources/robot.svg build/tests/robot.svg
build/tests/WalkthroughRenderTests build/qa/walkthrough ../design/walkthrough/assets/Launch-plan.txt
