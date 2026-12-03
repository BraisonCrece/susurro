// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Susurro",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.0"),
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "3.1.0")
    ],
    targets: [
        .executableTarget(
            name: "Susurro",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts")
            ],
            path: "Sources/Susurro",
            linkerSettings: [
                // Sparkle.framework is embedded into Contents/Frameworks at packaging time (build-app.sh)
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
            ]
        ),
        .testTarget(
            name: "SusurroTests",
            dependencies: ["Susurro"],
            path: "Tests/SusurroTests"
        )
    ]
)
