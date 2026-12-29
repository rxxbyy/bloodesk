#!/bin/sh
# Builds build/Bloodesk.app. macOS ties permissions to the signature, so a lasting
# identity keeps them across rebuilds: BLOODESK_SIGN_ID if set, else the name in
# .signing-identity. Without either, the app is signed ad hoc and every rebuild
# loses its permissions.
set -eu
cd "$(dirname "$0")/.."
blood build -o build/bloodesk
app=build/Bloodesk.app
version=$(sed -n 's/^ *version: "\(.*\)"/\1/p' package.blood)
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp build/bloodesk "$app/Contents/MacOS/Bloodesk"
cp native/Bloodesk.icns LICENSE THIRD-PARTY-NOTICES.md "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Bloodesk</string>
<key>CFBundleIdentifier</key><string>dev.bloodesk.widget</string>
<key>CFBundleExecutable</key><string>Bloodesk</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>CFBundleIconFile</key><string>Bloodesk</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Bloodesk listens only after you click the drop or press its shortcut.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Bloodesk turns what you say into a request, on this Mac.</string>
</dict></plist>
PLIST
id=${BLOODESK_SIGN_ID:-}
[ -n "$id" ] || id=$(cat .signing-identity 2>/dev/null || true)
[ -n "$id" ] || id=-
# Apple stamps the time only for its own certificates, and needs it to notarize.
stamp=--timestamp=none
case $id in "Developer ID"*) stamp=--timestamp ;; esac
codesign --force --options runtime $stamp --entitlements scripts/Bloodesk.entitlements --sign "$id" "$app"
echo "Built $app"
