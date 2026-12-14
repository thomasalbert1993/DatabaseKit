// swift-tools-version: 6.2

import PackageDescription
import CompilerPluginSupport

// The swift-syntax products a macros plugin is built with.
let macroPluginDependencies: [Target.Dependency] = [
    .product(name: "SwiftSyntax", package: "swift-syntax"),
    .product(name: "SwiftDiagnostics", package: "swift-syntax"),
    .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
    .product(name: "SwiftCompilerPlugin", package: "swift-syntax")
]

// Core Data exists on Apple platforms only. Its engine is still declared everywhere, so that a
// dependent can name it under a platform condition (`.when(platforms: [.iOS])`) from a manifest
// evaluated on Linux: its sources are guarded by `#if canImport(CoreData)` and compile to an empty
// module there. Its tests are left out of a Linux or Android build of the package.
#if canImport(CoreData)
let coreDataTestTargets: [Target] = [
    .testTarget(name: "DatabaseKitCoreDataTests", dependencies: ["DatabaseKitCoreData", "DatabaseKitCoreDataTestSupport"]),
    .testTarget(
        name: "DatabaseKitCoreDataMacrosTests",
        dependencies: [
            "DatabaseKitCoreData",
            "DatabaseKitMacrosPlugin",
            "DatabaseKitCoreDataTestSupport",
            .product(name: "SwiftSyntaxMacrosTestSupport", package: "swift-syntax")
        ]
    )
]
#else
let coreDataTestTargets: [Target] = []
#endif

let package = Package(
    name: "DatabaseKit",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
        .tvOS(.v18),
        .watchOS(.v11),
        .visionOS(.v2)
    ],
    products: [
        // The core: protocols, typed queries, conversions and the macro declarations, without a storage engine.
        .library(name: "DatabaseKit", targets: ["DatabaseKit"]),
        // The engines: one `Database` and `DatabaseContext` each. A file imports the core and one engine.
        .library(name: "DatabaseKitGRDB", targets: ["DatabaseKitGRDB"]),
        // Ephemeral databases, recording loggers and test models, per engine.
        .library(name: "DatabaseKitGRDBTestSupport", targets: ["DatabaseKitGRDBTestSupport"]),
        .library(name: "DatabaseKitCoreData", targets: ["DatabaseKitCoreData"]),
        .library(name: "DatabaseKitCoreDataTestSupport", targets: ["DatabaseKitCoreDataTestSupport"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
        // The macros' implementation, compiler plugins built with the package.
        .package(url: "https://github.com/swiftlang/swift-syntax.git", "601.0.0"..<"700.0.0")
    ],
    targets: [
        // The core and the macros plugin: `@Entity`, `@Attribute`, `@Relationship`, `@Stored`, `@StorageOnly`
        // serve both engines, `@Entity(store:)` choosing the storage they generate.
        .target(name: "DatabaseKit", dependencies: ["DatabaseKitMacrosPlugin"]),
        .macro(name: "DatabaseKitMacrosPlugin", dependencies: macroPluginDependencies),
        .testTarget(name: "DatabaseKitTests", dependencies: ["DatabaseKit"]),

        // GRDB
        .target(
            name: "DatabaseKitGRDB",
            dependencies: ["DatabaseKit", .product(name: "GRDB", package: "GRDB.swift")]
        ),
        .target(name: "DatabaseKitGRDBTestSupport", dependencies: ["DatabaseKitGRDB"]),
        .testTarget(name: "DatabaseKitGRDBTests", dependencies: ["DatabaseKitGRDB", "DatabaseKitGRDBTestSupport"]),
        .testTarget(
            name: "DatabaseKitGRDBMacrosTests",
            dependencies: [
                "DatabaseKitGRDB",
                "DatabaseKitMacrosPlugin",
                "DatabaseKitGRDBTestSupport",
                .product(name: "SwiftSyntaxMacrosTestSupport", package: "swift-syntax")
            ],
            exclude: ["Fixtures"]
        ),

        // Core Data (empty modules where the framework is missing)
        .target(name: "DatabaseKitCoreData", dependencies: ["DatabaseKit"]),
        .target(name: "DatabaseKitCoreDataTestSupport", dependencies: ["DatabaseKitCoreData"])
    ] + coreDataTestTargets
)
