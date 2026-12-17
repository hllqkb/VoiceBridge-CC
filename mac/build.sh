#!/usr/bin/env bash
# Builds VoiceBridge.app (Apple Silicon or Intel, whichever you build on).
# Usage: mac/build.sh [version]
set -euo pipefail

VERSION="${1:-0.0.0-dev}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$HERE")"
APP="$ROOT/dist/VoiceBridge.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O "$HERE/main.swift" "$HERE/EditPlan.swift" -o "$APP/Contents/MacOS/VoiceBridge"
sed "s/__VERSION__/${VERSION#v}/g" "$HERE/Info.plist" > "$APP/Contents/Info.plist"
cp "$HERE/Mic.icns" "$APP/Contents/Resources/Mic.icns"
cp "$ROOT/web/index.html" "$ROOT/web/mic.png" "$ROOT/web/desktop.json" "$APP/Contents/Resources/"

# Ad-hoc signature (no paid Apple developer account needed).
codesign --force --deep --sign "${VB_SIGN_ID:--}" "$APP"
echo "Built $APP"
