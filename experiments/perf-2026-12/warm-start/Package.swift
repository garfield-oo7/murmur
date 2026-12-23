// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Warm",
    platforms: [.macOS(.v27)],
    targets: [
        .executableTarget(name: "Warm", swiftSettings: [.swiftLanguageMode(.v5)]),
        // Opens the real microphone. Only for the user to run, by hand: see mic-test.sh.
        .executableTarget(name: "MicTest", swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
