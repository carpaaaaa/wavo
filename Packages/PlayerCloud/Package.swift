// swift-tools-version: 6.0
import PackageDescription

// Il client del server del progetto: account, profili, amici, ascolti, libreria, playlist, classifiche, notifiche e
// le stanze dove si ascolta insieme. Solo Foundation, così un giorno compila anche su Linux e Windows.
let package = Package(
    name: "PlayerCloud",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "PlayerCloud", targets: ["PlayerCloud"])],
    dependencies: [.package(path: "../PlayerModels")],
    targets: [
        .target(name: "PlayerCloud", dependencies: [.product(name: "PlayerModels", package: "PlayerModels")]),
        .testTarget(name: "PlayerCloudTests",
                    dependencies: ["PlayerCloud", .product(name: "PlayerModels", package: "PlayerModels")],
                    resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v6]
)
