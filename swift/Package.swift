// swift-tools-version: 6.3
import PackageDescription
let package = Package(name: "OpenTideConstants", platforms: [.macOS(.v12), .iOS(.v15)], products: [.library(name: "OpenTideConstants", targets: ["OpenTideConstants"])], targets: [.systemLibrary(name: "CZlib"), .target(name: "OpenTideConstants", dependencies: ["CZlib"], resources: [.process("Resources")]), .testTarget(name: "OpenTideConstantsTests", dependencies: ["OpenTideConstants"])])
