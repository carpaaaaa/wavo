// swift-tools-version: 6.0
import PackageDescription

// Il cuore del lettore senza niente di Apple: testi a tempo, cataloghi, sorgenti dell'audio, coda. Solo Foundation,
// così un giorno compila anche su Linux e Windows.
let package = Package(
    name: "PlayerCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "PlayerCore", targets: ["PlayerCore"])],
    dependencies: [.package(path: "../PlayerModels")],
    targets: [
        .target(name: "PlayerCore", dependencies: [.product(name: "PlayerModels", package: "PlayerModels")]),
        .testTarget(name: "PlayerCoreTests",
                    dependencies: ["PlayerCore", .product(name: "PlayerModels", package: "PlayerModels")],
                    resources: [.copy("Fixtures")]),
    ]
)
