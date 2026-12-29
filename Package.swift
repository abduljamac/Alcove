// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "alcove",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "AlcoveApp", targets: ["AlcoveApp"]),
        .executable(name: "alcove", targets: ["Tool"]),
    ],
    targets: [
        .target(name: "AlcoveKit"),
        .target(name: "DisplayBridge", cSettings: [.unsafeFlags(["-fobjc-arc"])]),
        .executableTarget(name: "AlcoveApp", dependencies: ["AlcoveKit", "DisplayBridge"]),
        .executableTarget(name: "Tool", dependencies: ["AlcoveKit"]),
        .testTarget(name: "AlcoveTests", dependencies: ["AlcoveKit", "AlcoveApp", "DisplayBridge"]),
    ]
)
