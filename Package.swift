// swift-tools-version: 6.0
import PackageDescription

// Game rules and their tests. The app itself is built by Spectra.xcodeproj.
let package = Package(
    name: "Spectra",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "SpectraCore", targets: ["SpectraCore"])],
    targets: [
        .target(name: "SpectraCore"),
        .testTarget(name: "SpectraCoreTests", dependencies: ["SpectraCore"]),
    ],
    swiftLanguageModes: [.v5]
)
