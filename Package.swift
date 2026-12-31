// swift-tools-version: 5.10
import PackageDescription
let package = Package(name: "Harbor", platforms: [.macOS(.v14)], targets: [
    .target(name: "SwiftTerm", path: "Vendor/SwiftTerm", exclude: ["Mac/README.md", "Apple/Metal/Shaders.metal"]),
    .executableTarget(name: "Harbor", dependencies: ["SwiftTerm"]),
    .testTarget(name: "HarborTests", dependencies: ["Harbor"])
])
