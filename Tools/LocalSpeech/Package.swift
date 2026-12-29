// swift-tools-version: 6.4
import PackageDescription

// Only builds that bundle the offline helper need to resolve this dependency.
let package = Package(
    name: "MurmurLocalSpeech",
    platforms: [.macOS(.v27)],
    dependencies: [.package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: [])],
    targets: [
        .executableTarget(name: "MurmurLocalSpeech", dependencies: [
            .product(name: "FluidAudio", package: "FluidAudio")
        ])
    ]
)
