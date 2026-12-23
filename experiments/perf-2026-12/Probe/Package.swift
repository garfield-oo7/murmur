// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Probe",
    platforms: [.macOS(.v27)],
    targets: [.executableTarget(name: "Probe", swiftSettings: [.swiftLanguageMode(.v5)])]
)
