// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AcidScopeCLI",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "acidscope", targets: ["AcidScopeCLI"]),
        .library(name: "AcidScopeCLICore", targets: ["AcidScopeCLICore"])
    ],
    dependencies: [
        .package(path: "../../Packages/AcidScopeProtocol"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-nio.git", "2.70.0"..<"2.96.0")
    ],
    targets: [
        .target(
            name: "AcidScopeCLICore",
            dependencies: [
                .product(name: "AcidScopeProtocol", package: "AcidScopeProtocol"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "NIOCore", package: "swift-nio", condition: .when(platforms: [.linux, .windows])),
                .product(name: "NIOPosix", package: "swift-nio", condition: .when(platforms: [.linux, .windows])),
                .product(name: "NIOHTTP1", package: "swift-nio", condition: .when(platforms: [.linux, .windows])),
                .product(name: "NIOWebSocket", package: "swift-nio", condition: .when(platforms: [.linux, .windows]))
            ]
        ),
        .executableTarget(
            name: "AcidScopeCLI",
            dependencies: ["AcidScopeCLICore"]
        ),
        .testTarget(
            name: "AcidScopeCLITests",
            dependencies: [
                "AcidScopeCLICore",
                .product(name: "AcidScopeProtocol", package: "AcidScopeProtocol"),
                .product(name: "NIOCore", package: "swift-nio", condition: .when(platforms: [.linux, .windows])),
                .product(name: "NIOPosix", package: "swift-nio", condition: .when(platforms: [.linux, .windows])),
                .product(name: "NIOHTTP1", package: "swift-nio", condition: .when(platforms: [.linux, .windows])),
                .product(name: "NIOWebSocket", package: "swift-nio", condition: .when(platforms: [.linux, .windows]))
            ]
        )
    ]
)
