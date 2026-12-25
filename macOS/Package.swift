// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ESPresenseDashboard",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [
        .library(name: "PresenceCore", targets: ["PresenceCore"]),
        .executable(name: "ESPresenseDashboard", targets: ["ESPresenseApp"]),
        .executable(name: "PresenceProbe", targets: ["PresenceProbe"])
    ],
    targets: [
        .target(name: "PresenceCore"),
        .executableTarget(name: "ESPresenseApp", dependencies: ["PresenceCore"]),
        .executableTarget(name: "PresenceProbe", dependencies: ["PresenceCore"]),
        .testTarget(name: "PresenceCoreTests", dependencies: ["PresenceCore"])
    ]
)
