// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "FirstEdit",
  platforms: [.macOS(.v14)],
  dependencies: [.package(name: "RaystepDriver", path: "../..")],
  targets: [
    .executableTarget(name: "FirstEdit", dependencies: [
      .product(name: "RaystepDriver", package: "RaystepDriver")
    ])
  ])
