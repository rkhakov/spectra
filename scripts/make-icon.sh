#!/bin/sh
# Renders the AppIcon PNGs with the game's ball shader into the asset catalog.
# Rerun after changing the ball shader or scripts/icon/main.swift.
set -e
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p build
xcrun swiftc -O -swift-version 5 scripts/icon/main.swift App/Shaders.swift App/Renderer.swift -o build/make-icon
build/make-icon App/Assets.xcassets/AppIcon.appiconset
