// swift-tools-version: 5.10
import PackageDescription

let package = Package(
  name: "DevHarbor", platforms: [.macOS(.v14)],
  products: [.executable(name: "DevHarbor", targets: ["DevHarbor"])],
  targets: [
    .target(name: "HarborKit"),
    .executableTarget(name: "DevHarbor", dependencies: ["HarborKit"]),
    .testTarget(name: "HarborKitTests", dependencies: ["HarborKit", "DevHarbor"]),
  ])
