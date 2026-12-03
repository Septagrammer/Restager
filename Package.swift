// swift-tools-version:5.10
import PackageDescription

// SwiftPM Package.swift platform is for Swift API availability only.
// The Assets.car PlatformVersion (what System Settings uses to pick rendering pipeline)
// is set separately by actool's --minimum-deployment-target in build.sh.
let package = Package(
    name: "Restager",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Restager", targets: ["Restager"]),
    ],
    targets: [
        .executableTarget(
            name: "Restager",
            path: "Sources/Restager",
            exclude: ["Info.plist", "Icon.icns", "Assets.xcassets"],
            // Link the private SkyLight framework for SLS-prefixed
            // cross-Space window APIs used by SpaceMover.swift. Apple
            // doesn't ship a public umbrella header but the binary
            // exports the SLS symbols we use; @_silgen_name resolves
            // them at link time once SkyLight is in the link list.
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-F/System/Library/PrivateFrameworks",
                    "-Xlinker", "-framework",
                    "-Xlinker", "SkyLight",
                ]),
            ]
        ),
        .testTarget(
            name: "RestagerTests",
            dependencies: ["Restager"],
            path: "Tests/RestagerTests"
        ),
    ]
)
