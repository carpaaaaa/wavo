// swift-tools-version: 6.0
import PackageDescription

// Portare dentro playlist e libreria da altri servizi, solo per vie pulite: Foundation e nient'altro.
let package = Package(
    name: "PlayerImport",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "PlayerImport", targets: ["PlayerImport"])],
    dependencies: [.package(path: "../PlayerModels")],
    targets: [
        .target(name: "PlayerImport", dependencies: [.product(name: "PlayerModels", package: "PlayerModels")]),
        .testTarget(name: "PlayerImportTests", dependencies: ["PlayerImport"], resources: [.copy("Fixtures")]),
    ]
)
