import FluidAudio
import Foundation

// Stdin and stdout carry length-prefixed frames. Audio is mono Float32 at 16 kHz.
// An empty reply lets the parent keep its live Apple result.
func read(_ count: Int) throws -> Data? {
    var bytes = Data()
    while bytes.count < count {
        guard let chunk = try FileHandle.standardInput.read(upToCount: count - bytes.count), !chunk.isEmpty else { return nil }
        bytes.append(chunk)
    }
    return bytes
}

func reply(_ text: String) throws {
    var size = UInt32(text.utf8.count).littleEndian
    var bytes = withUnsafeBytes(of: &size) { Data($0) }
    bytes.append(contentsOf: text.utf8)
    try FileHandle.standardOutput.write(contentsOf: bytes)
}

enum Engine {
    case cohere(CoherePipeline.LoadedModels)
    case parakeet(AsrModels)

    func transcribe(_ samples: [Float]) async throws -> String {
        switch self {
        case .cohere(let models):
            let result = try await CoherePipeline().transcribeLong(
                audio: samples, models: models, language: .english, transcriptMode: .clean, skipSilentWindows: true)
            return result.cappedWindows == 0 ? result.text : ""
        case .parakeet(let models):
            let manager = AsrManager(models: models)
            var state = try TdtDecoderState()
            return try await manager.transcribe(samples, decoderState: &state, language: Language(rawValue: "en")).text
        }
    }
}

guard CommandLine.arguments.count == 3 else { exit(64) }
let folder = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
ModelHub.offlineMode = true
let engine: Engine
switch CommandLine.arguments[1] {
case "cohere":
    engine = .cohere(try await CoherePipeline.loadModels(encoderDir: folder, decoderDir: folder, vocabDir: folder,
                                                        model: .transcribe2Nano))
case "parakeet":
    engine = .parakeet(try AsrModels.loadLocal(from: folder, version: .ultra))
default:
    exit(64)
}
try reply("ready")
while let header = try read(4) {
    let size = header.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
    guard size > 0, size <= 1_200 * 16_000 * 4, size % 4 == 0, let audio = try read(size) else { break }
    var samples = [Float](repeating: 0, count: size / 4)
    _ = samples.withUnsafeMutableBytes { audio.copyBytes(to: $0) }
    guard samples.count >= 4_800, samples.allSatisfy(\.isFinite) else { try reply(""); continue }
    try reply((try? await engine.transcribe(samples)) ?? "")
}
