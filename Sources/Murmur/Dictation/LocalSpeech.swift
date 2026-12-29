import AVFoundation
import Foundation
import Observation
import Speech

nonisolated enum LocalModel: String, Sendable, CaseIterable {
    case cohere, parakeet

    var subpath: String { self == .cohere ? "cohere-nano/q8" : "parakeet-ultra" }
    var files: [String] {
        switch self {
        case .cohere:
            ["cohere_encoder_v3.mlmodelc", "cohere_decoder_cache_external_v5_int8.mlmodelc",
             "cohere_cross_kv.mlmodelc", "vocab.json"]
        case .parakeet:
            ["Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc", "Preprocessor.mlmodelc", "parakeet_vocab.json"]
        }
    }

    static func roots(environment: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
        if let path = environment["MURMUR_MODELS_DIR"], !path.isEmpty { return [URL(filePath: path)] }
        if let path = environment["OPEN_GRANOLA_HOME"], !path.isEmpty { return [URL(filePath: path).appending(path: "Models")] }
        return ["Murmur", "OpenGranola"].map { URL.applicationSupportDirectory.appending(path: "\($0)/Models") }
    }

    func directory(under roots: [URL] = roots()) -> URL? {
        roots.map { $0.appending(path: subpath) }.first { folder in
            files.allSatisfy { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
        }
    }

    static var helper: URL? {
        let bundle = Bundle.main
        let path = bundle.bundleURL.pathExtension == "app"
            ? bundle.bundleURL.appending(path: "Contents/Helpers/MurmurLocalSpeech")
            : bundle.executableURL?.deletingLastPathComponent().appending(path: "MurmurLocalSpeech")
        guard let path, FileManager.default.isExecutableFile(atPath: path.path) else { return nil }
        return path
    }

    var available: Bool { Self.helper != nil && directory() != nil }

    /// Never type a guess over silence or replace a long dictation with a truncated answer.
    static func preferred(_ candidate: String?, over apple: String) -> String? {
        guard let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, !apple.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let count = apple.split(whereSeparator: \.isWhitespace).count
        let proposed = text.split(whereSeparator: \.isWhitespace).count
        guard proposed <= max(8, count * 2), count < 8 || proposed * 2 >= count else { return nil }
        return text
    }
}

/// The extra recognizer only sees audio while selected. It receives one finished recording
/// through a private pipe, never an audio file or access to the microphone.
nonisolated enum LocalAudio {
    static let maximumBytes = 20 * 60 * 16_000 * MemoryLayout<Float>.size

    @concurrent static func file(_ url: URL) async throws -> Data {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var pcm = PCM()
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            try pcm.add(buffer)
        }
        try pcm.add(nil)
        return pcm.data
    }

    static func collect(_ stream: AsyncStream<AnalyzerInput>) -> Task<Data?, Never> {
        Task.detached(priority: .userInitiated) {
            var pcm = PCM()
            do {
                for await input in stream {
                    guard !Task.isCancelled else { return nil }
                    try pcm.add(input.buffer)
                }
                try pcm.add(nil)
                return pcm.data.isEmpty || Task.isCancelled ? nil : pcm.data
            } catch {
                return nil
            }
        }
    }

    /// Keep Float32 PCM out of AnalyzerInput, which expects the speech module's specific format.
    private struct PCM {
        private var converter: AVAudioConverter?
        private(set) var data = Data()

        mutating func add(_ buffer: AVAudioPCMBuffer?) throws {
            if converter == nil, let buffer, let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) {
                converter = AVAudioConverter(from: buffer.format, to: format)
            }
            guard let converter, buffer == nil || buffer?.format == converter.inputFormat else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let frames = Double(buffer?.frameLength ?? 0) * 16_000 / converter.inputFormat.sampleRate
            guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: AVAudioFrameCount(frames) + 4096)
            else { throw CocoaError(.fileReadCorruptFile) }
            let end = buffer == nil
            var pending = buffer
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, status in
                status.pointee = end ? .endOfStream : pending == nil ? .noDataNow : .haveData
                defer { pending = nil }
                return pending
            }
            if let error { throw error }
            let count = Int(out.frameLength) * MemoryLayout<Float>.size
            guard status != .error, data.count + count <= maximumBytes, let samples = out.floatChannelData?[0] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            withExtendedLifetime(out) { data.append(UnsafeRawPointer(samples).assumingMemoryBound(to: UInt8.self), count: count) }
        }
    }
}

@Observable final class LocalSpeechStatus {
    nonisolated enum Phase: Equatable {
        case idle, loading(LocalModel), ready(LocalModel), failed(LocalModel)
    }

    static let shared = LocalSpeechStatus()
    fileprivate(set) var phase = Phase.idle
}

/// All mutable worker state and blocking pipe I/O live on the same serial queue.
nonisolated final class LocalSpeech: @unchecked Sendable {
    static let shared = LocalSpeech()
    private let queue = DispatchQueue(label: "murmur.local-speech", qos: .userInitiated)
    private var worker: Worker?
    private var expiration: DispatchWorkItem?

    private func publish(_ phase: LocalSpeechStatus.Phase) {
        DispatchQueue.main.async { LocalSpeechStatus.shared.phase = phase }
    }

    func prepare(_ model: LocalModel?) {
        queue.async { self.open(model) }
    }

    func isReady(_ model: LocalModel) async -> Bool {
        await withCheckedContinuation { reply in
            queue.async {
                self.open(model)
                reply.resume(returning: self.worker?.model == model)
            }
        }
    }

    private func open(_ model: LocalModel?) {
        if worker?.model != model || worker?.process.isRunning == false {
            worker = nil
            if let model {
                publish(.loading(model))
                if let executable = LocalModel.helper, let directory = model.directory() {
                    worker = try? Worker(model: model, executable: executable, directory: directory)
                }
                publish(worker == nil ? .failed(model) : .ready(model))
            }
        }
        if model == nil { publish(.idle) }
        expireWhenIdle()
    }

    private func expireWhenIdle() {
        expiration?.cancel()
        guard worker != nil else { return }
        let expire = DispatchWorkItem { [weak self] in self?.open(nil) }
        expiration = expire
        queue.asyncAfter(deadline: .now() + 300, execute: expire)
    }

    func recognize(_ data: Data, model: LocalModel, deadline: ContinuousClock.Instant) async -> String? {
        await withCheckedContinuation { reply in
            queue.async {
                guard .now < deadline, let worker = self.worker, worker.model == model else {
                    return reply.resume(returning: nil)
                }
                do {
                    let text = try worker.transcribe(data)
                    self.expireWhenIdle()
                    reply.resume(returning: text)
                } catch {
                    self.worker = nil
                    self.publish(.failed(model))
                    reply.resume(returning: nil)
                }
            }
        }
    }

    private final class Worker {
        let model: LocalModel
        let process = Process()
        let input: FileHandle
        let output: FileHandle

        init(model: LocalModel, executable: URL, directory: URL) throws {
            self.model = model
            let request = Pipe(), response = Pipe()
            input = request.fileHandleForWriting
            output = response.fileHandleForReading
            guard fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw CocoaError(.fileWriteUnknown) }
            process.executableURL = executable
            process.arguments = [model.rawValue, directory.path]
            process.standardInput = request
            process.standardOutput = response
            process.standardError = FileHandle.nullDevice
            try process.run()
            let timeout = watchdog(seconds: 60)
            defer { timeout.cancel() }
            guard try receive() == "ready" else { throw CocoaError(.fileReadCorruptFile) }
        }

        deinit {
            try? input.close()
            try? output.close()
            if process.isRunning { process.terminate() }
        }

        private func watchdog(seconds: Int) -> DispatchWorkItem {
            let timeout = DispatchWorkItem { [process] in
                if process.isRunning { process.terminate() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(seconds), execute: timeout)
            return timeout
        }

        func transcribe(_ pcm: Data) throws -> String {
            guard !pcm.isEmpty, pcm.count <= LocalAudio.maximumBytes else { return "" }
            let timeout = watchdog(seconds: 6)
            defer { timeout.cancel() }
            var size = UInt32(pcm.count).littleEndian
            try input.write(contentsOf: withUnsafeBytes(of: &size) { Data($0) })
            try input.write(contentsOf: pcm)
            return try receive()
        }

        private func receive() throws -> String {
            let header = try read(4)
            let size = header.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            guard size <= 1_048_576, let text = String(data: try read(size), encoding: .utf8) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return text
        }

        private func read(_ count: Int) throws -> Data {
            var data = Data()
            while data.count < count {
                guard let chunk = try output.read(upToCount: count - data.count), !chunk.isEmpty else {
                    throw CocoaError(.fileReadUnknown)
                }
                data.append(chunk)
            }
            return data
        }
    }
}
