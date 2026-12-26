// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Tidybar",
    platforms: [.macOS(.v13)],
    targets: [
        // Logique pure (Foundation seulement) : testable sur macOS ET Linux.
        .target(name: "TidybarCore", path: "Sources/TidybarCore"),
        .executableTarget(name: "Tidybar", dependencies: ["TidybarCore"], path: "Sources/Tidybar"),
        .testTarget(name: "TidybarCoreTests", dependencies: ["TidybarCore"], path: "Tests/TidybarCoreTests"),
    ]
)
