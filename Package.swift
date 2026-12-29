// swift-tools-version: 6.4
import PackageDescription

// The app is a plain SwiftPM executable; scripts/install.sh wraps it into Murmur.app
// (Info.plist, resources, code signature). No Xcode project needed.
let package = Package(
    name: "Murmur",
    platforms: [.macOS(.v27)],
    products: [
        .executable(name: "Murmur", targets: ["Murmur"]),
        .library(name: "MurmurKit", targets: ["MurmurKit"]),
    ],
    targets: [
        // Text processing with no app dependencies: vocabulary, spoken paths/commands.
        .target(name: "MurmurCore", resources: [.copy("Resources/Vocabulary.txt")]),
        .executableTarget(name: "Murmur", dependencies: ["MurmurKit"], path: "Sources/MurmurLauncher"),
        .target(
            name: "MurmurKit",
            dependencies: ["MurmurCore"],
            path: "Sources/Murmur",
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        ),
        .testTarget(name: "MurmurCoreTests", dependencies: ["MurmurCore"],
                    exclude: ["EverydaySpeech.txt", "VoteCases.json"]),
        // The microphone's bookkeeping, with fakes: no test may open or start an audio engine.
        .testTarget(name: "MurmurTests", dependencies: ["MurmurKit"]),
    ]
)
