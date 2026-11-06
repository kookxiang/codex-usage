// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "CodexUsage", platforms: [.macOS(.v14)],
    products: [.library(name: "CodexUsageCore", targets: ["CodexUsageCore"]), .executable(name: "CodexUsage", targets: ["CodexUsage"])],
    targets: [.target(name: "CodexUsageCore", resources: [.copy("Resources/CodexMenuBar.svg")]), .executableTarget(name: "CodexUsage", dependencies: ["CodexUsageCore"]), .testTarget(name: "CodexUsageCoreTests", dependencies: ["CodexUsageCore", "CodexUsage"])])
