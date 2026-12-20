#!/bin/sh
# Builds Spectra.app in Release for Apple silicon and Intel, without a Developer ID
# (ad-hoc signed), and packs it with a link to /Applications into build/Spectra.dmg.
# Usage: scripts/make-dmg.sh [version], e.g. 1.0.0; without it the project's version stays.
set -e
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
xcodebuild -project Spectra.xcodeproj -scheme Spectra -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build/DerivedData -quiet \
  ${1:+MARKETING_VERSION=$1} build
rm -rf build/dmg build/Spectra.dmg
mkdir -p build/dmg
ditto build/DerivedData/Build/Products/Release/Spectra.app build/dmg/Spectra.app
ln -s /Applications build/dmg/Applications
hdiutil create -volname Spectra -srcfolder build/dmg -format UDZO -ov -quiet build/Spectra.dmg
echo "Wrote build/Spectra.dmg"
