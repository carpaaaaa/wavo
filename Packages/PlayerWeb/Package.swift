// swift-tools-version: 6.0
import PackageDescription

// Una sorgente che suona dentro una vista web nascosta: la pagina vera del sito, guidata da codice nativo.
// Solo piattaforme Apple (WebKit). Dipende dai modelli e da nient'altro.
let package = Package(
    name: "PlayerWeb",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "PlayerWeb", targets: ["PlayerWeb"])],
    dependencies: [.package(path: "../PlayerModels")],
    targets: [
        .target(name: "PlayerWeb",
                dependencies: [.product(name: "PlayerModels", package: "PlayerModels")],
                // `process`: gli script vanno sciolti nella cartella del pacchetto. Con `copy` dentro ci sarebbe una cartella
                // «Resources», che sul simulatore iOS fa rifiutare la firma («bundle format unrecognized»).
                resources: [.process("Resources")]),
        // la prova di fattibilità: carica il sito in una vista fuori schermo e stampa i fatti in JSON
        .executableTarget(name: "webcheck", dependencies: ["PlayerWeb"]),
        .testTarget(name: "PlayerWebTests",
                    dependencies: ["PlayerWeb", .product(name: "PlayerModels", package: "PlayerModels")],
                    resources: [.copy("Fixtures")]),
    ]
)
