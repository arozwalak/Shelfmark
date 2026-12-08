// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "Shelfmark",
  platforms: [.macOS(.v26)],
  dependencies: [
    .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1")
  ],
  targets: [
    .target(
      name: "ShelfmarkCore",
      dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
    ),
    .executableTarget(name: "Shelfmark", dependencies: ["ShelfmarkCore"]),
    .testTarget(
      name: "ShelfmarkCoreTests",
      dependencies: ["ShelfmarkCore", .product(name: "GRDB", package: "GRDB.swift")]
    ),
  ]
)
