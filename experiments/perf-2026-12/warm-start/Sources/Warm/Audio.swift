import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

// PROXIES. Everything here plays silence to the default OUTPUT. It never touches
// AVAudioEngine.inputNode or an input-enabled audio unit, so it can't open the microphone; the
// microphone's own start time and buffer sizes can only be measured by the script for the user.

/// Host time of the first render callback, and how often callbacks come.
final class Callbacks: @unchecked Sendable {
    // Written by one audio thread, read after the engine stopped.
    let times = UnsafeMutablePointer<UInt64>.allocate(capacity: 4096)
    let frames = UnsafeMutablePointer<UInt32>.allocate(capacity: 4096)
    let count = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    init() { count.pointee = 0; times.update(repeating: 0, count: 4096) }
    func reset() { count.pointee = 0; times.update(repeating: 0, count: 4096) }
    func hit(_ n: UInt32) {
        let i = count.pointee
        if i < 4096 { times[i] = mach_absolute_time(); frames[i] = n; count.pointee = i + 1 }
    }
    func firstMs(after start: UInt64) -> Double? { count.pointee > 0 ? r2(hostMs(times[0]) - hostMs(start)) : nil }
    var framesPerCallback: Int { count.pointee > 2 ? Int(frames[count.pointee / 2]) : 0 }
    deinit { times.deallocate(); frames.deallocate(); count.deallocate() }
}

func silentSource(_ calls: Callbacks) -> AVAudioSourceNode {
    AVAudioSourceNode { silent, _, frameCount, list in
        calls.hit(frameCount)
        for buffer in UnsafeMutableAudioBufferListPointer(list) { memset(buffer.mData, 0, Int(buffer.mDataByteSize)) }
        silent.pointee = true
        return noErr
    }
}

private func timed(_ work: () throws -> Void) rethrows -> Double {
    let t = mach_absolute_time()
    try work()
    return r2(hostMs(mach_absolute_time()) - hostMs(t))
}

func engineStart(reps: Int, gap: Double) async throws {
    func row(_ kind: String, _ rep: Int, _ values: [String: Any]) {
        emit(values.merging(["mode": "audio", "kind": kind, "rep": rep, "proxy": "output"]) { $1 })
    }
    for rep in 0..<reps {
        // Today's shape: everything at the press, in a new engine.
        let calls = Callbacks()
        var engine: AVAudioEngine!
        let press = mach_absolute_time()
        let build = timed {
            engine = AVAudioEngine()
            let source = silentSource(calls)
            engine.attach(source)
            engine.connect(source, to: engine.mainMixerNode, format: nil)
        }
        let prepare = timed { engine.prepare() }
        let start = try timed { try engine.start() }
        try await Task.sleep(for: .milliseconds(400))
        assertNotRecording()
        let pause = timed { engine.pause() }
        row("new engine", rep, ["buildMs": build, "prepareMs": prepare, "startMs": start, "pauseMs": pause,
                                "pressToFirstCallbackMs": calls.firstMs(after: press) as Any, "ioFrames": calls.framesPerCallback])
        try await Task.sleep(for: .seconds(gap))

        // paused, then started again
        calls.reset()
        var t = mach_absolute_time()
        let restart = try timed { try engine.start() }
        try await Task.sleep(for: .milliseconds(400))
        let stop = timed { engine.stop() }
        row("paused engine", rep, ["startMs": restart, "stopMs": stop, "pressToFirstCallbackMs": calls.firstMs(after: t) as Any])
        try await Task.sleep(for: .seconds(gap))

        // stopped, prepared ahead, then started
        engine.prepare()
        try await Task.sleep(for: .seconds(gap))
        calls.reset()
        t = mach_absolute_time()
        let prepared = try timed { try engine.start() }
        try await Task.sleep(for: .milliseconds(400))
        row("prepared engine", rep, ["startMs": prepared, "stopMs": timed { engine.stop() },
                                     "pressToFirstCallbackMs": calls.firstMs(after: t) as Any])
        try await Task.sleep(for: .seconds(gap))

        try await halStart(rep: rep, gap: gap, row: row)
    }
}

/// The same with a plain AUHAL unit: no engine, and none of its private default-device aggregate.
private func halStart(rep: Int, gap: Double, row: (String, Int, [String: Any]) -> Void) async throws {
    let calls = Callbacks()
    var unit: AudioUnit?
    let press = mach_absolute_time()
    let build = timed {
        var d = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
                                          componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &d), AudioComponentInstanceNew(component, &unit) == noErr, let unit else {
            fail("no AUHAL")
        }
        var device = defaultDevice(input: false)
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, 4)
        var callback = AURenderCallbackStruct(inputProc: { ref, flags, _, _, frames, list in
            Unmanaged<Callbacks>.fromOpaque(ref).takeUnretainedValue().hit(frames)
            for buffer in UnsafeMutableAudioBufferListPointer(list!) { memset(buffer.mData, 0, Int(buffer.mDataByteSize)) }
            flags.pointee.insert(.unitRenderAction_OutputIsSilence)
            return noErr
        }, inputProcRefCon: Unmanaged.passUnretained(calls).toOpaque())
        AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback,
                             UInt32(MemoryLayout<AURenderCallbackStruct>.size))
    }
    let initialize = timed { _ = AudioUnitInitialize(unit!) }
    let start = timed { _ = AudioOutputUnitStart(unit!) }
    try await Task.sleep(for: .milliseconds(400))
    assertNotRecording()
    let stop = timed { _ = AudioOutputUnitStop(unit!) }
    row("new AUHAL", rep, ["buildMs": build, "prepareMs": initialize, "startMs": start, "stopMs": stop,
                           "pressToFirstCallbackMs": calls.firstMs(after: press) as Any, "ioFrames": calls.framesPerCallback])
    try await Task.sleep(for: .seconds(gap))
    calls.reset()
    let t = mach_absolute_time()
    let again = timed { _ = AudioOutputUnitStart(unit!) }
    try await Task.sleep(for: .milliseconds(400))
    row("initialized AUHAL", rep, ["startMs": again, "stopMs": timed { _ = AudioOutputUnitStop(unit!) },
                                   "pressToFirstCallbackMs": calls.firstMs(after: t) as Any])
    AudioUnitUninitialize(unit!)
    AudioComponentInstanceDispose(unit!)
    withExtendedLifetime(calls) {}
    try await Task.sleep(for: .seconds(gap))
}

/// How a tap hands audio over for each size asked for, against the IO cycle that drives the graph
/// (which is what an AVAudioSinkNode's block or an AUHAL input callback would see).
func tapSizes() async throws {
    for asked in [256, 1024, 2400, 4800, 9600] as [AVAudioFrameCount] {
        let engine = AVAudioEngine()
        let calls = Callbacks()
        let source = silentSource(calls)
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: nil)
        let format = engine.mainMixerNode.outputFormat(forBus: 0)
        let taps = Bag<(frames: Int, at: UInt64, lateMs: Double)>(capacity: 512)
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: asked, format: format) { buffer, when in
            let now = mach_absolute_time()
            let end = hostMs(when.hostTime) + 1000 * Double(buffer.frameLength) / format.sampleRate
            taps.add((Int(buffer.frameLength), now, hostMs(now) - end))
        }
        engine.prepare()
        try engine.start()
        try await Task.sleep(for: .milliseconds(1500))
        assertNotRecording()
        engine.mainMixerNode.removeTap(onBus: 0)
        engine.stop()
        let all = taps.all
        let gaps = zip(all, all.dropFirst()).map { hostMs($1.at) - hostMs($0.at) }.sorted()
        emit(["mode": "tap", "proxy": "output", "askedFrames": Int(asked), "rate": format.sampleRate,
              "gotFrames": Array(Set(all.map(\.frames))).sorted(), "buffers": all.count,
              "gapMsMedian": gaps.isEmpty ? -1 : r2(gaps[gaps.count / 2]), "ioFrames": calls.framesPerCallback,
              "ioMs": r2(1000 * Double(calls.framesPerCallback) / format.sampleRate),
              "startToFirstTapAfterFirstIOMs": all.isEmpty ? -1 : r2(hostMs(all[0].at) - hostMs(calls.times[0]))])
    }
}
