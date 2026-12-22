// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AcidScopeCore",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "AcidScopeAudio", targets: ["AcidScopeAudio"]),
        .library(name: "AcidScopeRender", targets: ["AcidScopeRender"]),
        .library(name: "AcidScopePresets", targets: ["AcidScopePresets"]),
        .library(name: "AcidScopeControl", targets: ["AcidScopeControl"])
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
            name: "AcidScopeAudio",
            dependencies: ["AcidScopeProtocol", "CNDIBridge"],
            path: "Sources/AcidScopeAudio",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AppKit")
            ]
        ),
        .target(
            name: "AcidScopeRender",
            dependencies: ["AcidScopeProtocol", "AcidScopeAudio", "CProjectMBridge", "CNDIBridge"],
            path: "Sources/AcidScopeRender",
            linkerSettings: [
                .linkedFramework("IOSurface"),
                .linkedFramework("OpenGL"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreText"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit")
            ]
        ),
        .target(
            name: "AcidScopePresets",
            dependencies: ["AcidScopeProtocol"],
            path: "Sources/AcidScopePresets",
            linkerSettings: [
                .linkedFramework("CoreServices")
            ]
        ),
        .target(
            name: "AcidScopeControl",
            dependencies: ["AcidScopeProtocol", "AcidScopeAudio", "AcidScopeRender", "AcidScopePresets"],
            path: "Sources/AcidScopeControl",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics")
            ]
        ),
        .testTarget(
            name: "AcidScopeCoreTests",
            dependencies: [
                "AcidScopeRender",
                "AcidScopeAudio",
                "AcidScopePresets",
                "AcidScopeControl",
                "AcidScopeProtocol"
            ],
            path: "Tests/AcidScopeCoreTests"
        )
    ]
)
