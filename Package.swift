// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MacOSJarvis",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "MacOSJarvis",
            path: "Sources/MacOSJarvis",
            exclude: ["Orb/Particles.metal"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
