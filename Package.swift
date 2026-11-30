// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AlexTools",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "AlexTools", targets: ["AlexTools"])],
    targets: [
        .target(name: "RelayCore"),
        .target(name: "ThermalSensors", linkerSettings: [.linkedFramework("CoreFoundation"), .linkedFramework("IOKit")]),
        .executableTarget(name: "AlexTools", dependencies: ["RelayCore", "ThermalSensors"])
    ]
)
