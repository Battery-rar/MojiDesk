#!/bin/bash
# End-to-end verification of forced GIF delivery with a real ⌘V posted to a separate app.
# Run from a terminal that has Accessibility and Input Monitoring permission.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/MojiDeckGIFVerify.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

APP="$WORK/PasteReceiver.app"
mkdir -p "$APP/Contents/MacOS"
xcrun swiftc -O -parse-as-library -swift-version 6 -framework AppKit -framework ImageIO \
  -framework UniformTypeIdentifiers \
  "$ROOT/Tools/PasteReceiver/PasteReceiver.swift" -o "$APP/Contents/MacOS/PasteReceiver"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.mojideck.PasteReceiver</string>
  <key>CFBundleExecutable</key><string>PasteReceiver</string>
  <key>CFBundleName</key><string>PasteReceiver</string>
  <key>CFBundleDisplayName</key><string>PasteReceiver</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign - --timestamp=none "$APP" >/dev/null

xcrun swiftc -O -parse-as-library -swift-version 6 -framework AppKit -framework SwiftUI \
  -framework Carbon -framework ImageIO -framework UniformTypeIdentifiers -framework CryptoKit \
  "$ROOT/MojiDeck/Media/MediaFile.swift" \
  "$ROOT/MojiDeck/Media/MediaPayload.swift" \
  "$ROOT/MojiDeck/Settings/GIFOutputSettings.swift" \
  "$ROOT/MojiDeck/System/PasteService.swift" \
  "$ROOT/Tools/VerifyGIFPaste/verify.swift" \
  -o "$WORK/verify_gif_paste"

"$WORK/verify_gif_paste" "$APP"
