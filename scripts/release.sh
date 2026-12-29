#!/bin/sh
# Builds build/Bloodesk-VERSION.dmg and its checksum, ready for a GitHub release.
#
# With an Apple "Developer ID Application" certificate as the signing identity and
# BLOODESK_NOTARY_PROFILE naming a profile saved by `xcrun notarytool
# store-credentials`, Apple also notarizes it, so it opens without a warning.
# Otherwise people must allow it once in System Settings.
set -eu
cd "$(dirname "$0")/.."
version=$(sed -n 's/^ *version: "\(.*\)"/\1/p' package.blood)
grep -q "$version" acp.blood || { echo "acp.blood names another version."; exit 1; }
[ -n "${BLOODESK_SIGN_ID:-}" ] || [ -s .signing-identity ] || { echo "No signing identity: people would lose their permissions with every update."; exit 1; }
blood check
blood test
./scripts/bundle.sh
dmg=build/Bloodesk-$version.dmg
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
ditto build/Bloodesk.app "$tmp/Bloodesk.app"
ln -s /Applications "$tmp/Applications"
rm -f "$dmg"
hdiutil create -quiet -volname "Bloodesk $version" -srcfolder "$tmp" -format UDZO "$dmg"
if [ -n "${BLOODESK_NOTARY_PROFILE:-}" ]; then
    xcrun notarytool submit "$dmg" --keychain-profile "$BLOODESK_NOTARY_PROFILE" --wait
    xcrun stapler staple "$dmg"
else
    echo "Not notarized: macOS will ask people to allow it in System Settings."
fi
(cd build && shasum -a 256 "Bloodesk-$version.dmg" > "Bloodesk-$version.dmg.sha256" && cat "Bloodesk-$version.dmg.sha256")
