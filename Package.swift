// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "AttachBar",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "AttachBar", targets: ["AttachBar"])
    ],
    targets: [
        // Reine Logik ohne UI: Regeln, Klassifikator, Kandidatensuche. Testbar ohne Rechte.
        .target(name: "AttachBarCore"),
        // Die eigentliche Menüleisten-App (AppKit + SwiftUI).
        .executableTarget(name: "AttachBar", dependencies: ["AttachBarCore"]),
        .testTarget(name: "AttachBarCoreTests", dependencies: ["AttachBarCore"])
    ],
    swiftLanguageVersions: [.v5]
)
