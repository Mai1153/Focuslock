#!/bin/bash
# Baut FocusLock.app (universal: Apple Silicon + Intel) und ein ZIP. Nur auf macOS ausführbar.
set -euo pipefail
cd "$(dirname "$0")"
VERSION="${VERSION:-1.0.0}"
OUT="build"
APP="$OUT/FocusLock.app"

swift build -c release --arch arm64 --arch x86_64
BIN=".build/apple/Products/Release"

rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/FocusLock" "$APP/Contents/MacOS/FocusLock"
cp "$BIN/focuslockd" "$APP/Contents/Resources/focuslockd"
cp Resources/install.sh "$APP/Contents/Resources/install.sh"
sed "s/__VERSION__/$VERSION/g" Resources/Info.plist > "$APP/Contents/Info.plist"

# Icon
ICONSET="$OUT/AppIcon.iconset"; mkdir -p "$ICONSET"
python3 scripts/make_icon.py "$OUT/icon1024.png"
for s in 16 32 64 128 256 512; do
  sips -z $s $s "$OUT/icon1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$OUT/icon1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc-Signatur (ohne Apple-Developer-Konto). Beim ersten Start: Rechtsklick › Öffnen.
codesign --force --sign - "$APP/Contents/Resources/focuslockd"
codesign --force --deep --sign - "$APP"

ditto -c -k --keepParent "$APP" "$OUT/FocusLock-macOS.zip"
echo "Fertig: $OUT/FocusLock-macOS.zip"
file "$APP/Contents/MacOS/FocusLock"
