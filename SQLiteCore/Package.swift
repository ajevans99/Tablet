// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SQLiteCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "SQLiteCore", targets: ["SQLiteCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.1"),
    ],
    targets: [
        .target(
            name: "SQLiteCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
        ),
        .testTarget(
            name: "SQLiteCoreTests",
            dependencies: ["SQLiteCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
