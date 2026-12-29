#!/bin/bash
# Builds dist/Gust.app and signs it with your Apple Development certificate, if there is one.
# macOS ties notification permission to the signature. Set SIGN_IDENTITY to choose another, or "-" for ad hoc.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
app=dist/Gust.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Gust" "$app/Contents/MacOS/Gust"
cp Support/Info.plist "$app/Contents/Info.plist"

iconset="$(mktemp -d)/AppIcon.iconset"
swift Support/make-icon.swift "$iconset"
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$iconset")"

identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')}"
if [ -z "$identity" ]; then
    echo "No Apple Development certificate found. Signing ad hoc; notifications may not work." >&2
    identity=-
fi
codesign --force --options runtime --sign "$identity" "$app"
echo "$app"
