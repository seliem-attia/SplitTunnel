#!/bin/bash
# Builds dist/SplitTunnel.app: menu bar app + helper + patched mihomo + scripts.
#   bash scripts/build-app.sh            (builds mihomo first if it is missing or its patches changed)
# Signs ad hoc. For distribution sign with a Developer ID and notarize (see README).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
VERSION=$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/SplitTunnelCore/Paths.swift)
STAMP="$(cat mihomo/COMMIT mihomo/build.sh mihomo/patches/*.patch | shasum -a 256)"
[ -x build/mihomo ] && [ "$(cat build/mihomo.stamp 2>/dev/null)" = "$STAMP" ] || bash mihomo/build.sh

swift build -c release --arch arm64 --arch x86_64 2>/dev/null || swift build -c release
BIN="$(swift build -c release --show-bin-path 2>/dev/null)"
[ -x "$BIN/SplitTunnel" ] || BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"

APP="dist/SplitTunnel.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/helper"
sed "s/__VERSION__/$VERSION/g" Resources/Info.plist > "$APP/Contents/Info.plist"
cp "$BIN/SplitTunnel" "$APP/Contents/MacOS/SplitTunnel"
cp -R Resources/en.lproj "$APP/Contents/Resources/"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
H="$APP/Contents/Resources/helper"
cp "$BIN/splittunnel-helper" "$BIN/splittunnelctl" "$BIN/splittunnel-probe" "$H/"
cp build/mihomo "$H/mihomo"
cp scripts/install-helper.sh scripts/uninstall.sh "$H/"
chmod 755 "$H"/*

codesign --force --sign - "$H/mihomo" "$H/splittunnel-helper" "$H/splittunnelctl" "$H/splittunnel-probe"
( cd "$H" && shasum -a 256 splittunnel-helper splittunnelctl splittunnel-probe mihomo install-helper.sh uninstall.sh > SHA256SUMS )
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP ($VERSION)"
cat "$H/SHA256SUMS"
