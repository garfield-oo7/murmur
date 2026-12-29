import AVFoundation
import Foundation
import Speech
import Testing
@testable import MurmurKit

struct LocalSpeechTests {
    @Test func explicitModelRootsNeverFallThroughToAnotherLibrary() throws {
        let test = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let models = test.appending(path: "Models")
        let environment = ["MURMUR_MODELS_DIR": models.path, "OPEN_GRANOLA_HOME": "/not-used"]
        #expect(LocalModel.roots(environment: environment).map(\.path) == [models.path])
        #expect(LocalModel.roots(environment: ["OPEN_GRANOLA_HOME": test.path]).map(\.path) == [models.path])
        defer { try? FileManager.default.removeItem(at: test) }
        for model in LocalModel.allCases {
            let folder = models.appending(path: model.subpath)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in model.files {
                #expect(model.directory(under: [models]) == nil)
                try Data().write(to: folder.appending(path: file))
            }
            #expect(model.directory(under: [models])?.path == folder.path)
        }
    }

    @Test func fallBackOnSilenceEmptyAnswersAndLargeLengthChanges() {
        let apple = "Please send this message before the end of today"
        #expect(LocalModel.preferred("Good morning!", over: "") == nil)
        #expect(LocalModel.preferred(nil, over: apple) == nil)
        #expect(LocalModel.preferred("  ", over: apple) == nil)
        #expect(LocalModel.preferred("Send.", over: apple) == nil)
        #expect(LocalModel.preferred(apple, over: "Please") == nil)
        #expect(LocalModel.preferred("  Open Granola.  ", over: "Open Carola.") == "Open Granola.")
    }

    @Test(arguments: [16_000, 44_100, 48_000])
    func fileAndMicrophonePathsProduceMono16kPCM(rate: Int) async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate)))
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<rate {
            for c in 0..<2 { buffer.floatChannelData?[c][i] = 0.25 }
        }
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let file = try AVAudioFile(forWriting: url, settings: settings)
        try file.write(from: buffer)
        file.close()
        let data = try await LocalAudio.file(url)
        #expect(abs(data.count / 4 - 16_000) < 8)
        #expect(abs(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16_000, as: Float.self) } - 0.25) < 0.01)
    }

    @Test func appleAudioIsAlsoAvailableForTheFinalPass() async throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600))
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<1600 { buffer.int16ChannelData?[0][i] = 8192 }
        let pipe = InputPipe()
        pipe.prepareSamples()
        let audio = try #require(ConvertedAudio(buffer: buffer, startTime: nil))
        pipe.yield(audio)
        let collector = LocalAudio.collect(try #require(pipe.takeSamples()))
        #expect(pipe.takeSamples() == nil)
        pipe.stopRetainingInputs()
        pipe.yield(audio)
        pipe.closeWithSilence(0.1)
        pipe.finish()
        let samples = try #require(await collector.value)
        #expect(samples.count == 4800 * 4)
        #expect(samples.withUnsafeBytes { $0.loadUnaligned(as: Float.self) } == 0.25)
        #expect(samples.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4600 * 4, as: Float.self) } == 0)
    }

    @Test func aMissingSecondPassReleasesItsEarlySamples() throws {
        let pipe = InputPipe()
        #expect(pipe.takeSamples() == nil)
        pipe.prepareSamples()
        pipe.stopRetainingInputs()
        #expect(pipe.takeSamples() == nil)
        pipe.finish()
        pipe.prepareSamples()
        #expect(pipe.takeSamples() == nil)
    }

    @Test func concurrentStopsDeliverOneTailToAllThreeStreams() async throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        buffer.frameLength = 512
        buffer.int16ChannelData![0].initialize(repeating: 2048, count: 512)
        let audio = try #require(ConvertedAudio(buffer: buffer, startTime: .zero))
        let pipe = InputPipe()
        pipe.prepareSamples()
        pipe.yield(audio)
        let preview = pipe.makeMirrorStream()
        let samples = try #require(pipe.takeSamples())
        pipe.stopRetainingInputs()
        pipe.closeWithSilence(0.1)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<10 { group.addTask { pipe.finish() } }
        }
        pipe.yield(audio)
        var mainFrames: [Int] = [], previewFrames: [Int] = [], localFrames: [Int] = []
        for await chunk in pipe.stream { mainFrames.append(Int((chunk.bufferDuration.seconds * 16_000).rounded())) }
        for await chunk in preview { previewFrames.append(Int((chunk.bufferDuration.seconds * 16_000).rounded())) }
        for await chunk in samples {
            if localFrames.isEmpty { #expect(chunk.buffer === buffer) }
            localFrames.append(Int(chunk.buffer.frameLength))
        }
        #expect(mainFrames == [512, 1600])
        #expect(mainFrames == previewFrames)
        #expect(mainFrames == localFrames)
        #expect(pipe.stats.buffers == 1)
        #expect(pipe.stats.inputs.isEmpty)
    }
}
