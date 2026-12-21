// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "RaystepDriver",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "RaystepDriver", targets: ["RaystepDriver"]),
    .executable(name: "raystep-driver", targets: ["DriverCLI"]),
  ],
  targets: [
    .target(name: "RaystepDriver"),
    .executableTarget(name: "DriverCLI", dependencies: ["RaystepDriver"]),
    .testTarget(name: "RaystepDriverTests", dependencies: ["RaystepDriver"]),
  ],
  swiftLanguageModes: [.v5])
