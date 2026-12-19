// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PhotoCTL",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "PhotoCTLCore", targets: ["PhotoCTLCore"]),
        .library(name: "PhotoCTLKit", targets: ["PhotoCTLKit"]),
        .executable(name: "PhotoCTLCapabilityHost", targets: ["PhotoCTLCapabilityHost"]),
    ],
    targets: [
        .target(
            name: "PhotoCTLCore"
        ),
        .target(
            name: "PhotoCTLObjC",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("Photos"),
            ]
        ),
        .target(
            name: "PhotoCTLKit",
            dependencies: ["PhotoCTLCore", "PhotoCTLObjC"],
            linkerSettings: [
                .linkedFramework("Photos"),
                .linkedFramework("ImageIO"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Vision"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreServices"),
            ]
        ),
        .executableTarget(
            name: "PhotoCTLCapabilityHost",
            dependencies: ["PhotoCTLCore", "PhotoCTLKit"],
            exclude: ["Info.plist", "Host.entitlements"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Photos"),
            ]
        ),
        .testTarget(
            name: "PhotoCTLCoreTests",
            dependencies: ["PhotoCTLCore", "PhotoCTLKit", "PhotoCTLObjC"]
        ),
    ]
)
