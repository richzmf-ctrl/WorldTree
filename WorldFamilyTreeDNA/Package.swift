// swift-tools-version:5.9
// WorldTreeKit: the platform-independent engine of WorldFamilyTree DNA.
// It builds on iOS (inside the app) and on Linux/macOS (for `swift test` in CI).
import PackageDescription

let package = Package(
    name: "WorldTreeKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "WorldTreeKit", targets: ["WorldTreeKit"]),
    ],
    targets: [
        // Linux only: the system SQLite library. Apple platforms use the SDK's SQLite3 module.
        .systemLibrary(name: "CSQLite", path: "Sources/CSQLite"),
        .target(
            name: "WorldTreeKit",
            dependencies: [.target(name: "CSQLite", condition: .when(platforms: [.linux]))],
            path: "Sources/WorldTreeKit"
        ),
        .testTarget(
            name: "WorldTreeKitTests",
            dependencies: ["WorldTreeKit"],
            path: "Tests/WorldTreeKitTests",
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
