// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "TypeAloud",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/mattt/AnySpeechRecognizer.git", exact: "0.4.1")
    ],
    targets: [
        .executableTarget(name: "TypeAloud", dependencies: ["AnySpeechRecognizer"], path: "Sources"),
        .testTarget(name: "TypeAloudTests", dependencies: ["TypeAloud"], path: "Tests")
    ]
)
