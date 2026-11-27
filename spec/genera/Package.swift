// swift-tools-version: 6.0
import PackageDescription

// Il generatore dei dati di prova condivisi (`spec/fixtures`): chiama le funzioni pubbliche dei pacchetti Swift e
// scrive in JSON quello che entra e quello che esce, così gli altri client possono controllare di dare gli stessi
// risultati. Si lancia con `swift run --package-path spec/genera` dalla cartella del progetto.
let package = Package(
    name: "genera",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../../Packages/PlayerModels"),
        .package(path: "../../Packages/PlayerCore"),
        .package(path: "../../Packages/PlayerAudio"),
    ],
    targets: [
        .executableTarget(name: "genera", dependencies: [
            .product(name: "PlayerModels", package: "PlayerModels"),
            .product(name: "PlayerCore", package: "PlayerCore"),
            .product(name: "PlayerDSP", package: "PlayerAudio"),
            .product(name: "PlayerAudio", package: "PlayerAudio"),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
