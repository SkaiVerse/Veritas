// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VeritasKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "DocumentModel", targets: ["DocumentModel"]),
        .library(name: "InkEngineMath", targets: ["InkEngineMath"]),
        .library(name: "NotabilityParser", targets: ["NotabilityParser"]),
        .library(name: "SearchCore", targets: ["SearchCore"]),
    ],
    targets: [
        .target(
            name: "DocumentModel",
            dependencies: []
        ),
        .target(
            name: "InkEngineMath",
            dependencies: ["DocumentModel"]
        ),
        .target(
            name: "NotabilityParser",
            dependencies: ["DocumentModel"]
        ),
        .target(
            name: "SearchCore",
            dependencies: ["DocumentModel"]
        ),
        .testTarget(
            name: "VeritasKitTests",
            dependencies: [
                "DocumentModel",
                "InkEngineMath",
                "NotabilityParser",
                "SearchCore",
            ]
        ),
    ]
)
