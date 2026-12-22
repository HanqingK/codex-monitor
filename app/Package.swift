// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "CodexMonitorMenu",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MonitorCore", path: "Core"),
        .executableTarget(name: "CodexMonitorMenu", dependencies: ["MonitorCore"], path: "MenuBar", swiftSettings: [.unsafeFlags(["-parse-as-library"])]),
        .executableTarget(name: "MonitorTests", dependencies: ["MonitorCore"], path: "Tests/MonitorTests", swiftSettings: [.unsafeFlags(["-parse-as-library"])])
    ]
)
