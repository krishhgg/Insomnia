// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Insomnia",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .executable(
            name: "Insomnia",
            targets: ["InsomniaMain"]
        ),
    ],
    targets: [
        // Library target keeping the Insomnia module name so tests compile
        // these files once instead of twice as a testable executable target.
        .target(
            name: "Insomnia",
            path: "Sources/Insomnia",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .executableTarget(
            name: "InsomniaMain",
            dependencies: ["Insomnia"],
            path: "Sources/InsomniaMain",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        // Test-only C target. Its constructor points INSOMNIA_HOME at a temp
        // directory when the test bundle loads, before any test can log.
        .target(
            name: "InsomniaTestHome",
            path: "Tests/InsomniaTestHome"
        ),
        .testTarget(
            name: "InsomniaTests",
            // InsomniaMain keeps the Insomnia executable product built
            // beside the test bundle for PackagingTests and ResumeFrozenCommandTests.
            dependencies: ["Insomnia", "InsomniaMain", "InsomniaTestHome"],
            path: "Tests/InsomniaTests",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
