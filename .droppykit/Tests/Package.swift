// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PrestoTestSuite",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../..")
    ],
    targets: [
        .testTarget(
            name: "PrestoTests",
            dependencies: [
                .product(name: "Presto", package: "sharp")
            ]
        )
    ]
)
