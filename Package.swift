// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "CenBrowserHub", platforms: [.macOS(.v14)],
    products: [.executable(name: "CenBrowserHub", targets: ["Desktop"]),
               .executable(name: "CenBrowserHubWorker", targets: ["Worker"])],
    targets: [
        .target(name: "Bridge"), .target(name: "Core", dependencies: ["Bridge"]),
        .executableTarget(name: "Worker", dependencies: ["Core", "Bridge"]),
        .executableTarget(name: "Desktop", dependencies: ["Core"])
    ]
)
