// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Fable",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        // Command Line Tools don't bundle XCTest or swift-testing, so pull
        // swift-testing in as a source dependency pinned to the local toolchain.
        .package(url: "https://github.com/swiftlang/swift-testing.git", revision: "swift-6.2-RELEASE"),
    ],
    targets: [
        .executableTarget(
            name: "Fable",
            path: "Sources/Fable",
            resources: [
                .copy("Resources/versions.json"),
                .copy("Resources/areweanticheatyet.json"),
                .copy("Resources/areweanticheatyet-LICENSE.txt"),
                .copy("Resources/canary"),
                .process("Resources/en.lproj"),
                .process("Resources/es.lproj"),
                .process("Resources/pt.lproj"),
            ]
        ),
        // The new interface on a pretend engine, for testing it with people.
        // Runs no Wine, installs nothing, and shares no data with Fable.
        .executableTarget(name: "FableReview", path: "Sources/FableReview"),
        .testTarget(
            name: "FableTests",
            dependencies: [
                "Fable",
                .product(name: "Testing", package: "swift-testing"),
            ],
            path: "Tests/FableTests"
        ),
    ]
)
