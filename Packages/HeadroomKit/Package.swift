// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HeadroomKit",
    platforms: [.macOS(.v14)],
    products: [.library(name: "HeadroomKit", targets: ["HeadroomKit"])],
    targets: [
        .target(
            name: "HeadroomKit",
            resources: [.copy("Catalog/rules.json")],
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(name: "HeadroomKitTests", dependencies: ["HeadroomKit"], resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v6]
)
