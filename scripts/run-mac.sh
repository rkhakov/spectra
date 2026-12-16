#!/bin/sh
# Builds the macOS app from Spectra.xcodeproj into build/ and opens it.
# Extra arguments go to `open`, e.g. --env SPECTRA_DEMO=1 for the demo board (Debug only).
set -e
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
CONFIG="${CONFIG:-Release}"
xcodebuild -project Spectra.xcodeproj -scheme Spectra -configuration "$CONFIG" \
  -destination 'platform=macOS' -derivedDataPath build/DerivedData -quiet build
APP="build/DerivedData/Build/Products/$CONFIG/Spectra.app"
pkill -x Spectra && sleep 1 || true
open "$@" "$APP"
