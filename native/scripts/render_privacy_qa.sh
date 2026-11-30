#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_root"
output="$project_root/build/qa/privacy"
mkdir -p "$output" build/ModuleCache
stage="$(mktemp -d "${TMPDIR:-/tmp}/dabin-privacy-render.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/DaBin Privacy Render.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -X Resources/PrivacyPolicy.md "$app/Contents/Resources/PrivacyPolicy.md"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.dabin.qa.privacy-render</string>
<key>CFBundleExecutable</key><string>PrivacyRenderTests</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
# The policy's shared help controls depend on BoardComponents and AppState.
# Use the production inventory so this fixture keeps their complete dependency
# closure while supplying its own isolated application entry point.
python3 scripts/compile_render_fixture.py --source Tests/PrivacyRenderTests.swift \
  --output "$app/Contents/MacOS/PrivacyRenderTests"
"$app/Contents/MacOS/PrivacyRenderTests" "$output" > "$output/privacy-render.log" 2>&1
cat "$output/privacy-render.log"
