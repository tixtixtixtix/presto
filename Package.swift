// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Presto",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "Presto", type: .dynamic, targets: ["Presto"])
    ],
    dependencies: [
        .package(url: "https://gitlab.com/droppyformac1/droppykit.git", from: "1.30.0")
    ],
    targets: [
        .target(
            name: "Presto",
            dependencies: [.product(name: "DroppyKit", package: "droppykit")],
            exclude: ["Localizable.xcstrings"]
        ),
        .executableTarget(
            name: "PrestoHarness",
            dependencies: [
                "Presto",
                .product(name: "DroppyKitHarness", package: "droppykit")
            ]
        )
    ]
)
