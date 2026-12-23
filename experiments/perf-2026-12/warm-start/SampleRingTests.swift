import AVFoundation
import Foundation
import Testing
@testable import Murmur

// Throwaway checks for capture.patch that need no microphone: see README.md.

/// Reader and writer on threads of their own, as in the app (the reader blocks, so it must never
/// run on the concurrency pool).
@Test func ringKeepsEverySampleInOrder() {
    for _ in 0..<50 {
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
        // 204,800 samples fit in the ring, so none may be dropped however slow the reader is.
        #expect(next == total)
        #expect(ordered)
        #expect(through == UInt64(total))
        #expect(ring.droppedCount == 0 && ring.firstHostTime == 1)
    }
}

/// 512-frame blocks must give the recognizer the same audio as today's 4,800-frame ones.
@Test func smallBlocksConvertToTheSameAudio() throws {
    let input = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    func convert(_ block: Int) -> [Int16] {
        let converter = HostClockConverter(from: input, to: output)!
        var out: [Int16] = []
        func take(_ made: AVAudioPCMBuffer) { out += UnsafeBufferPointer(start: made.int16ChannelData![0], count: Int(made.frameLength)) }
        var at = 0
        while at < 48000 {
            let n = min(block, 48000 - at)
            let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(n))!
            buffer.frameLength = AVAudioFrameCount(n)
            for i in 0..<n { buffer.floatChannelData![0][i] = Float(sin(Double(at + i) * 0.05) * 0.4) }
            if let made = converter.convert(buffer, hostTime: 1) { take(made.buffer) }
            at += n
        }
        if let made = converter.finish() { take(made.buffer) }
        return out
    }
    let (large, small) = (convert(4800), convert(512))
    #expect(large.count == small.count)
    #expect(zip(large, small).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
}
