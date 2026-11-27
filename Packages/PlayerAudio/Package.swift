// swift-tools-version: 6.0
import PackageDescription

// Il motore audio in due strati: PlayerDSP è matematica pura (solo Foundation, gira ovunque),
// PlayerAudio la suona sulle piattaforme Apple.
let package = Package(
    name: "PlayerAudio",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "PlayerDSP", targets: ["PlayerDSP"]),
        .library(name: "PlayerAudio", targets: ["PlayerAudio"]),
        .executable(name: "playcheck", targets: ["playcheck"]),
    ],
    targets: [
        .target(name: "PlayerDSP", resources: [.copy("Resources/eq-presets.json")]),
        .target(name: "PlayerAudio", dependencies: ["PlayerDSP"]),
        .executableTarget(name: "playcheck", dependencies: ["PlayerAudio", "PlayerDSP"], path: "Examples/playcheck"),
        .testTarget(name: "PlayerDSPTests", dependencies: ["PlayerDSP"]),
        .testTarget(name: "PlayerAudioTests", dependencies: ["PlayerAudio", "PlayerDSP"]),
    ],
    swiftLanguageModes: [.v6]
)
