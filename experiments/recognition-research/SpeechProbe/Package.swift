// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "SpeechProbe",
    platforms: [.macOS(.v27)],
    targets: [
        .executableTarget(name: "SpeechProbe", path: "Sources"),
    ]
)
