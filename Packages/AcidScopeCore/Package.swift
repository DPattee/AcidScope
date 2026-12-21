// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AcidScopeCore",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "AcidScopeRender", targets: ["AcidScopeRender"])
    ],
    dependencies: [
        .package(path: "../AcidScopeProtocol")
    ],
    targets: [
        .binaryTarget(
            name: "libprojectM",
            path: "../../ThirdParty/projectM/libprojectM.xcframework"
        ),
        .target(
            name: "CProjectMBridge",
            dependencies: ["libprojectM"],
            path: "Sources/CProjectMBridge",
            publicHeadersPath: "include",
            cSettings: [
                .define("GL_SILENCE_DEPRECATION", to: "1")
            ],
            linkerSettings: [
                .linkedFramework("OpenGL"),
                .linkedFramework("IOSurface"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "CNDIBridge",
            path: "Sources/CNDIBridge",
            publicHeadersPath: "include"
        ),
        .target(
            name: "AcidScopeRender",
            dependencies: ["AcidScopeProtocol", "CProjectMBridge", "CNDIBridge"],
            path: "Sources/AcidScopeRender",
            linkerSettings: [
                .linkedFramework("IOSurface"),
                .linkedFramework("OpenGL")
            ]
        ),
        .testTarget(
            name: "AcidScopeCoreTests",
            dependencies: ["AcidScopeRender"],
            path: "Tests/AcidScopeCoreTests"
        )
    ]
)
