// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "CenProxy", platforms: [.macOS(.v14)],
    products: [.executable(name: "CenProxy", targets: ["Desktop"]),
               .executable(name: "CenProxyWorker", targets: ["Worker"])],
    targets: [
        .target(name: "Bridge"), .target(name: "Core", dependencies: ["Bridge"]),
        .executableTarget(name: "Worker", dependencies: ["Core", "Bridge"]),
        .executableTarget(name: "Desktop", dependencies: ["Core"])
    ]
)
