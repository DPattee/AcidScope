// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AcidScopeProtocol",
    platforms: [
        .macOS(.v15),
        .iOS(.v17)
    ],
    products: [
        .library(
            name: "AcidScopeProtocol",
            targets: ["AcidScopeProtocol"]
        )
    ],
    targets: [
        .target(
            name: "AcidScopeProtocol",
            path: "Sources/AcidScopeProtocol"
        ),
        .testTarget(
            name: "AcidScopeProtocolTests",
            dependencies: ["AcidScopeProtocol"],
            path: "Tests/AcidScopeProtocolTests"
        )
    ]
)
