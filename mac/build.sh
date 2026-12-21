#!/usr/bin/env bash
# Builds VoiceBridge.app for the machine you build on, or for both Apple Silicon
# and Intel with VB_UNIVERSAL=1.
# Usage: mac/build.sh [version]
set -euo pipefail

VERSION="${1:-0.0.0-dev}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$HERE")"
APP="$ROOT/dist/VoiceBridge.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

SOURCES=("$HERE/main.swift" "$HERE/EditPlan.swift" "$HERE/WindowState.swift" "$HERE/TLS.swift" "$HERE/Targets.swift" "$HERE/Devices.swift" "$HERE/Tunnel.swift")
# Target macOS 12 (the LSMinimumSystemVersion), not the build machine's own version.
# VB_UNIVERSAL=1 builds for both Apple Silicon and Intel (the release build does this).
if [ "${VB_UNIVERSAL:-0}" = "1" ]; then
  OBJ="$(mktemp -d)"
  for ARCH in arm64 x86_64; do
    swiftc -O -target "$ARCH-apple-macos12" "${SOURCES[@]}" -o "$OBJ/VoiceBridge-$ARCH"
  done
  lipo -create "$OBJ/VoiceBridge-arm64" "$OBJ/VoiceBridge-x86_64" -output "$APP/Contents/MacOS/VoiceBridge"
  rm -rf "$OBJ"
else
  swiftc -O -target "$(uname -m)-apple-macos12" "${SOURCES[@]}" -o "$APP/Contents/MacOS/VoiceBridge"
fi
sed "s/__VERSION__/${VERSION#v}/g" "$HERE/Info.plist" > "$APP/Contents/Info.plist"
cp "$HERE/Mic.icns" "$APP/Contents/Resources/Mic.icns"
cp "$ROOT/web/index.html" "$ROOT/web/landing.html" "$ROOT/web/sw.js" "$ROOT/web/manifest.webmanifest" \
   "$ROOT/web/icon-192.png" "$ROOT/web/icon-512.png" "$ROOT/web/mic.png" "$ROOT/web/desktop.json" "$APP/Contents/Resources/"
# Public access setup, shipped inside the app so a downloaded copy can run it too.
cp "$HERE/tunnel-setup.sh" "$APP/Contents/Resources/tunnel-setup.sh"

# Ad-hoc signature (no paid Apple developer account needed).
codesign --force --deep --sign "${VB_SIGN_ID:--}" "$APP"
echo "Built $APP"
