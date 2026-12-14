// swift-tools-version: 6.2
import PackageDescription

// A Core Data host of the shared entity file: builds `Shared/PortableNote.swift` with
// `DatabaseKitCoreData` only.
let package = Package(
    name: "CoreDataHost",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "CoreDataHost", targets: ["CoreDataHost"])],
    dependencies: [.package(name: "DatabaseKit", path: "../../..")],
    targets: [
        .target(name: "CoreDataHost", dependencies: [.product(name: "DatabaseKitCoreData", package: "DatabaseKit")])
    ]
)
