// swift-tools-version: 6.0
import PackageDescription

// I modelli condivisi da tutti i moduli e da tutte le piattaforme: solo Foundation, niente di Apple.
let package = Package(
    name: "PlayerModels",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "PlayerModels", targets: ["PlayerModels"])],
    targets: [
        .target(name: "PlayerModels"),
        .testTarget(name: "PlayerModelsTests", dependencies: ["PlayerModels"]),
    ]
)
