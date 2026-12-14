// swift-tools-version: 6.2
import PackageDescription

// A GRDB host of the shared entity file: builds `Shared/PortableNote.swift` with
// `DatabaseKitGRDB` only, on Apple platforms, Linux and Android alike.
let package = Package(
    name: "GRDBHost",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "GRDBHost", targets: ["GRDBHost"])],
    dependencies: [.package(name: "DatabaseKit", path: "../../..")],
    targets: [
        .target(name: "GRDBHost", dependencies: [.product(name: "DatabaseKitGRDB", package: "DatabaseKit")])
    ]
)
