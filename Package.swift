// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "TypeAloud",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: ".vendor/AnySpeechRecognizer")
    ],
    targets: [
        .executableTarget(name: "TypeAloud", dependencies: ["AnySpeechRecognizer"], path: "Sources"),
        .testTarget(name: "TypeAloudTests", dependencies: ["TypeAloud", "AnySpeechRecognizer"], path: "Tests")
    ]
)
