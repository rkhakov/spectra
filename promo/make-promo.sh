#!/bin/sh
# Builds promo/build/promo, the trailer generator, together with the game's own
# renderer, shaders, board animation and rules. Usage of the binary: see promo/promo.swift.
set -e
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p promo/build
# BoardScene imports SpectraCore; here everything is one module.
sed '/^import SpectraCore$/d' App/BoardScene.swift > promo/build/BoardScene.swift
rm -f promo/build/promo
xcrun swiftc -O -swift-version 5 -module-name SpectraPromo -suppress-warnings \
    "$PWD/promo/promo.swift" promo/build/BoardScene.swift \
    App/Renderer.swift App/Shaders.swift Sources/SpectraCore/Game.swift \
    -o promo/build/promo
