// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "Qiqiao", platforms: [.macOS(.v15)],
  targets: [
    .executableTarget(name: "Qiqiao"),
    .testTarget(name: "QiqiaoTests", dependencies: ["Qiqiao"]),
  ])
