// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KonomiCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "KonomiCore", targets: ["KonomiCore"]),
    ],
    targets: [
        .target(name: "KonomiCore"),
        .testTarget(name: "KonomiCoreTests", dependencies: ["KonomiCore"], resources: [.copy("Fixtures")]),
    ]
)
