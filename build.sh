#!/bin/zsh
# Builds PDF Inspector in Release.
#   ./build.sh             leaves the app in build/
#   ./build.sh --install   puts it in /Applications
#   ./build.sh --dmg       packs it into a disk image in build/
#
# Local builds are signed ad hoc. The release workflow sets these variables to
# sign with a Developer ID and notarize the disk image:
#   SIGNING_IDENTITY   name or SHA-1 of the certificate
#   NOTARY_KEY         path of the App Store Connect API key (.p8)
#   NOTARY_KEY_ID      its key ID
#   NOTARY_ISSUER_ID   its issuer ID
set -euo pipefail
cd "$(dirname "$0")"

mode="${1:-}"
identity="${SIGNING_IDENTITY:--}"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

xcodebuild -project PDFInspector.xcodeproj -scheme PDFInspector -configuration Release \
    -destination "generic/platform=macOS" -derivedDataPath build/dd -quiet build
# Moved rather than copied, so "Open With" does not list the app twice
app="$stage/PDF Inspector.app"
mv "build/dd/Build/Products/Release/PDF Inspector.app" "$app"

timestamp="--timestamp"
[[ "$identity" == "-" ]] && timestamp="--timestamp=none"
codesign --force --options runtime "$timestamp" --sign "$identity" "$app"
codesign --verify --strict --deep "$app"

if [[ "$mode" == "--dmg" ]]; then
    version=$(defaults read "$app/Contents/Info" CFBundleShortVersionString)
    dmg="build/PDF-Inspector-$version.dmg"
    ln -s /Applications "$stage/Applications"
    hdiutil create -volname "PDF Inspector" -srcfolder "$stage" -format UDZO -ov -quiet "$dmg"
    if [[ "$identity" != "-" ]]; then
        codesign --timestamp --sign "$identity" "$dmg"
    fi
    if [[ -n "${NOTARY_KEY:-}" ]]; then
        xcrun notarytool submit "$dmg" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" \
            --issuer "$NOTARY_ISSUER_ID" --wait
        xcrun stapler staple "$dmg"
    fi
    echo "Ready: $PWD/$dmg"
    exit
fi

dest="$PWD/build"
[[ "$mode" == "--install" ]] && dest="/Applications"
rm -rf "$dest/PDF Inspector.app"
mv "$app" "$dest/"
echo "Ready: $dest/PDF Inspector.app"
