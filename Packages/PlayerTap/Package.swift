// swift-tools-version: 6.0
import PackageDescription

// L'equalizzatore sull'audio che esce dalle viste web: un tap di Core Audio sul processo di WebKit
// che lo rende, la catena di PlayerDSP in mezzo, e l'uscita vera in fondo. Solo macOS, dal 14.4.
let package = Package(
    name: "PlayerTap",
    platforms: [.macOS("14.4")],
    products: [
        .library(name: "PlayerTap", targets: ["PlayerTap"]),
        .executable(name: "tapcheck", targets: ["tapcheck"]),
    ],
    dependencies: [
        .package(path: "../PlayerAudio"),
        // solo per `observe`: la libreria non dipende dal lettore web
        .package(path: "../PlayerWeb"),
    ],
    targets: [
        .target(name: "PlayerTap", dependencies: [.product(name: "PlayerDSP", package: "PlayerAudio")]),
        // la prova a mano: elenca i processi audio e, se glielo si chiede, aggancia davvero un processo
        .executableTarget(name: "tapcheck", dependencies: ["PlayerTap", .product(name: "PlayerDSP", package: "PlayerAudio")]),
        // l'osservazione: una piastra muta fuori schermo e, mentre suona, l'elenco dei processi audio
        .executableTarget(name: "observe", dependencies: ["PlayerTap", .product(name: "PlayerWeb", package: "PlayerWeb")]),
        .testTarget(name: "PlayerTapTests", dependencies: ["PlayerTap", .product(name: "PlayerDSP", package: "PlayerAudio")]),
    ],
    swiftLanguageModes: [.v6]
)
