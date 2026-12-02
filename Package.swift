// swift-tools-version: 6.3
// Root manifest so SwiftPM can consume this repository by URL:
//   .package(url: "https://github.com/opentideconstants/sdk", from: "0.1.1")
// It exposes the same product and targets as swift/Package.swift, which stays
// the local development package used by the conformance runner and CI.
import PackageDescription
let package = Package(name: "OpenTideConstants", platforms: [.macOS(.v12), .iOS(.v15)], products: [.library(name: "OpenTideConstants", targets: ["OpenTideConstants"])], targets: [.systemLibrary(name: "CZlib", path: "swift/Sources/CZlib"), .target(name: "OpenTideConstants", dependencies: ["CZlib"], path: "swift/Sources/OpenTideConstants", resources: [.process("Resources")]), .testTarget(name: "OpenTideConstantsTests", dependencies: ["OpenTideConstants"], path: "swift/Tests/OpenTideConstantsTests")])
