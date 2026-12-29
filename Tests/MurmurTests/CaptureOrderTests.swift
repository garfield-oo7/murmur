import AVFoundation
import Foundation
import Speech
import Synchronization
import Testing
@testable import MurmurKit

// No microphone: a plain thread plays the audio thread's part.

/// Writes 512-frame blocks whose host time is simply the sample number.
private func write(_ ring: SampleRing, blocks: Range<Int>, pause: UInt32 = 0) {
    for block in blocks {
        let samples = (0..<512).map { Float(sin(Double(block * 512 + $0) * 0.05) * 0.4) }
        samples.withUnsafeBufferPointer {
            ring.write($0.baseAddress!, count: 512, hostTime: UInt64(block * 512) + 1, endHostTime: UInt64((block + 1) * 512))
        }
        if pause > 0 { usleep(pause) }
    }
}

/// A release at any moment while the audio thread keeps writing: everything up to the release is
/// in the pipe when `finish` returns, on one unbroken timeline, and nothing comes after it.
/// Other threads keep the pipe's lock busy, which widens the gap between converting and yielding.
@Test func releaseKeepsEveryBlockInOrder() async throws {
    let input = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    let done = Atomic(false)
    defer { done.store(true, ordering: .relaxed) }
    let current = Mutex<InputPipe?>(nil)
    for _ in 0..<3 {
        Thread { while !done.load(ordering: .relaxed) { _ = current.withLock { $0 }?.stats.buffers } }.start()
    }
    for round in 0..<400 {
        let forwarder = CaptureForwarder()
        let pipe = InputPipe()
        current.withLock { $0 = pipe }
        forwarder.start(try #require(HostClockConverter(from: input, to: output)), into: pipe, meter: nil)
        let ring = forwarder.ring
        Thread { write(ring, blocks: 0..<120, pause: 15) }.start()
        let released = 512 * (1 + round % 60)
        await forwarder.finish(through: UInt64(released), atMost: .seconds(10))
        let inputs = pipe.stats.inputs
        pipe.finish()

        var end = try #require(inputs.first?.bufferStartTime)
        var frames = 0
        var unbroken = true
        for input in inputs {
            if input.bufferStartTime != end { unbroken = false }
            end = end + input.bufferDuration
            frames += Int(CMTimeConvertScale(input.bufferDuration, timescale: 16000, method: .default).value)
        }
        #expect(unbroken)
        #expect(frames >= released / 3)
        // The audio thread may still be writing: nothing more may arrive.
        if round % 20 == 0 {
            try await Task.sleep(for: .milliseconds(20))
            #expect(pipe.stats.inputs.count == inputs.count)
        }
    }
}

/// The ring hands over whatever has gathered, so block sizes vary.
@Test func varyingBlocksLoseNothing() throws {
    let input = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    func convert(_ blocks: [Int]) throws -> [Int16] {
        let converter = try #require(HostClockConverter(from: input, to: output))
        var out: [Int16] = []
        func take(_ made: ConvertedAudio?) {
            guard let buffer = made?.buffer else { return }
            withExtendedLifetime(buffer) {
                out += UnsafeBufferPointer(start: buffer.int16ChannelData![0], count: Int(buffer.frameLength))
            }
        }
        var at = 0
        for block in blocks {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(block)))
            buffer.frameLength = AVAudioFrameCount(block)
            for i in 0..<block { buffer.floatChannelData![0][i] = Float(sin(Double(at + i) * 0.05) * 0.4) }
            at += block
            take(converter.convert(buffer, hostTime: 1))
        }
        take(converter.finish())
        return out
    }
    // Both 38,400 samples: as the tap gave them, and as a reader that sometimes falls behind does.
    let even = try convert(Array(repeating: 4800, count: 8))
    let uneven = try convert([1, 1, 8, 4, 1, 10, 6, 1, 5, 1, 7, 11, 1, 1, 8, 9].map { $0 * 512 })
    #expect(even.count == uneven.count)
    #expect(zip(even, uneven).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
}

@Test func releaseWithoutAnyAudioGivesUpAtTheLimit() async {
    let forwarder = CaptureForwarder()
    let pipe = InputPipe()
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    forwarder.start(HostClockConverter(from: format, to: output)!, into: pipe, meter: nil)
    await forwarder.finish(through: 1000, atMost: .milliseconds(20))
    #expect(pipe.stats.inputs.isEmpty)
}

@Test func aMissingSpeechFormatCannotSendRawMicrophoneSamplesToSpeech() throws {
    let raw = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: raw, frameCapacity: 512))
    buffer.frameLength = 512
    #expect(HostClockConverter(from: raw, to: raw) == nil)
    #expect(ConvertedAudio(buffer: buffer, startTime: .zero) == nil)
}

@Test func ringKeepsEverySampleInOrder() {
    for _ in 0..<20 {
        let ring = SampleRing()
        let total = 512 * 400
        nonisolated(unsafe) var (next, ordered, through) = (0, true, UInt64(0))
        let done = DispatchSemaphore(value: 0)
        Thread {
            while ring.read({ samples, count, t in
                for i in 0..<count where samples[i] != Float(next + i) { ordered = false }
                next += count
                if t > 0 { through = t }
            }) {}
            done.signal()
        }.start()
        Thread {
            for at in stride(from: 0, to: total, by: 512) {
                let block = (0..<512).map { Float(at + $0) }
                block.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: 512, hostTime: UInt64(at) + 1, endHostTime: UInt64(at + 512)) }
            }
            ring.close()
        }.start()
        #expect(done.wait(timeout: .now() + 20) == .success)
        #expect(next == total && ordered && through == UInt64(total))
        #expect(ring.droppedCount == 0 && ring.firstHostTime == 1)
    }
}

@Test func closedRingTakesNothingMore() {
    let ring = SampleRing()
    write(ring, blocks: 0..<1)
    ring.close()
    write(ring, blocks: 1..<2)
    var count = 0
    while ring.read({ _, n, _ in count += n }) {}
    #expect(count == 512)
}
