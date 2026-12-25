#!/bin/zsh
# Builds PDF Inspector in Release.
#   ./build.sh             leaves the app in build/
#   ./build.sh --install   puts it in /Applications
#   ./build.sh --dmg       also packs it into a disk image in build/
set -e
cd "$(dirname "$0")"
xcodebuild -project PDFInspector.xcodeproj -scheme PDFInspector -configuration Release \
    -destination "generic/platform=macOS" -derivedDataPath build/dd -quiet build
dest="$PWD/build"
[[ "$1" == "--install" ]] && dest="/Applications"
app="$dest/PDF Inspector.app"
rm -rf "$app"
# Moved rather than copied, so "Open With" does not list the app twice
mv "build/dd/Build/Products/Release/PDF Inspector.app" "$dest/"
echo "Ready: $app"

if [[ "$1" == "--dmg" ]]; then
    version=$(defaults read "$app/Contents/Info" CFBundleShortVersionString)
    stage=$(mktemp -d)
    cp -R "$app" "$stage/"
    ln -s /Applications "$stage/Applications"
    dmg="build/PDF-Inspector-$version.dmg"
    hdiutil create -volname "PDF Inspector" -srcfolder "$stage" -format UDZO -ov -quiet "$dmg"
    rm -rf "$stage"
    echo "Ready: $PWD/$dmg"
fi
