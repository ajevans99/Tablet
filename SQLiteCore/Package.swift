// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SQLiteCore",
    platforms: [.macOS("27.0"), .iOS("27.0"), .visionOS("27.0")],
    products: [
        .library(name: "SQLiteCore", targets: ["SQLiteCore"]),
        .library(name: "TabletMCP", targets: ["TabletMCP"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.1"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk", from: "1.0.0"),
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
        // Tablet's MCP server: tools over the databases open in the app, served on localhost.
        .target(
            name: "TabletMCP",
            dependencies: [
                "SQLiteCore",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "MCP", package: "swift-sdk"),
            ]
        ),
        .testTarget(
            name: "TabletMCPTests",
            dependencies: [
                "TabletMCP",
                "SQLiteCore",
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "MCP", package: "swift-sdk"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
