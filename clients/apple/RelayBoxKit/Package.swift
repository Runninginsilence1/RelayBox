// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RelayBoxKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "RelayBoxKit", targets: ["RelayBoxKit"])
    ],
    targets: [
        .target(
            name: "RelayBoxKit",
            path: "Sources/RelayBoxKit"
        )
    ]
)
