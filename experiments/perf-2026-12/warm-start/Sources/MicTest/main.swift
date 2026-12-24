import AudioToolbox
import AVFoundation
import Foundation

// OPENS THE REAL MICROPHONE. Run it yourself through mic-test.sh; no agent has run it.
// It counts and times buffers and throws the audio away: nothing is stored or recognized.

guard CommandLine.arguments.contains("--i-am-at-the-mac") else {
    print("This opens the microphone. Run ./mic-test.sh yourself.")
    exit(2)
}

var base = mach_timebase_info_data_t()
mach_timebase_info(&base)
func ms(_ ticks: UInt64) -> Double { Double(ticks) * Double(base.numer) / Double(base.denom) / 1e6 }
func show(_ v: Double) -> String { String(format: "%.1f ms", v) }

let clock = DateFormatter()
clock.dateFormat = "HH:mm:ss.SSS"
func step(_ text: String) { print("\n[\(clock.string(from: .now))] \(text)") }

/// Written by one audio thread, read after the hardware stopped.
final class Record: @unchecked Sendable {
    static let limit = 4096
    let at = UnsafeMutablePointer<UInt64>.allocate(capacity: limit)
    let host = UnsafeMutablePointer<UInt64>.allocate(capacity: limit)
    let frames = UnsafeMutablePointer<UInt32>.allocate(capacity: limit)
    let count = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    init() { count.pointee = 0 }
    func add(_ n: UInt32, _ hostTime: UInt64) {
        let i = count.pointee
        guard i < Self.limit else { return }
        (at[i], host[i], frames[i]) = (mach_absolute_time(), hostTime, n)
        count.pointee = i + 1
    }
    /// `late`: how long after its last sample a buffer arrives. Negative means the timestamp is
    /// not the moment of capture, and then the wait at release in capture.patch must be longer.
    func report(_ name: String, started: UInt64, rate: Double) {
        let n = count.pointee
        guard n > 2 else { return print("  \(name): only \(n) buffers") }
        let late = (1..<n).map { ms(at[$0]) - ms(host[$0]) - 1000 * Double(frames[$0]) / rate }.sorted()
        print("  \(name): first buffer \(show(ms(at[0]) - ms(started))) after start; first sample captured \(show(ms(host[0]) - ms(started))) after start;",
              "\(frames[n / 2]) frames each (\(show(1000 * Double(frames[n / 2]) / rate))); arrives \(show(late[late.count / 2])) after its last sample")
    }
}

guard await AVCaptureDevice.requestAccess(for: .audio) else { print("No microphone permission for this terminal."); exit(1) }

/// `change`: asks for another sound output while the engine is only prepared, as happens to a spare.
func engineCase(_ name: String, sink: Bool, idle: Double, change: Bool = false) async throws {
    let engine = AVAudioEngine()
    let record = Record()
    let observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
        print("  [\(clock.string(from: .now))] the engine posted a CONFIGURATION CHANGE")
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    let input = engine.inputNode
    // As Murmur does: point the engine at a device by its id. Does that alone post a change?
    var device = AudioDeviceID(0)
    var size: UInt32 = 4
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
    if let unit = input.audioUnit {
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, 4)
    }
    let format = input.outputFormat(forBus: 0)
    if sink {
        let node = AVAudioSinkNode { time, frames, _ in record.add(frames, time.pointee.mHostTime); return noErr }
        engine.attach(node)
        engine.connect(input, to: node, format: format)
    } else {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, when in record.add(buffer.frameLength, when.hostTime) }
    }
    engine.prepare()
    step("\(name): PREPARED, NOT STARTED for \(Int(idle)) s. Is the orange dot off?")
    if change { print("  NOW choose another sound output in Control Centre (or plug headphones in or out).") }
    try await Task.sleep(for: .seconds(idle))
    step("\(name): STARTED for 3 s. The orange dot should be on.")
    let t = mach_absolute_time()
    do { try engine.start() } catch { return print("  start() FAILED: \(error)") }
    print("  start() returned after \(show(ms(mach_absolute_time()) - ms(t)))")
    try await Task.sleep(for: .seconds(3))
    engine.pause()
    record.report(name, started: t, rate: format.sampleRate)
    step("\(name): PAUSED for 5 s. Is the orange dot off again?")
    try await Task.sleep(for: .seconds(5))
    let stopping = mach_absolute_time()
    engine.stop()
    print("  stop() took \(show(ms(mach_absolute_time()) - ms(stopping)))")
}

/// A plain input unit: no engine and none of its private default-device aggregate.
func halCase(frames asked: UInt32, idle: Double) async throws {
    var description = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
                                                componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
    var unit: AudioUnit!
    AudioComponentInstanceNew(AudioComponentFindNext(nil, &description)!, &unit)
    var (on, off): (UInt32, UInt32) = (1, 0)
    AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &on, 4)
    AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &off, 4)
    var device = AudioDeviceID(0)
    var size: UInt32 = 4
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
    AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, 4)
    var frames = asked
    AudioUnitSetProperty(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0, &frames, 4)
    var rate = 0.0
    size = 8
    address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate)
    let record = Record()
    // Only the timing is wanted, so the samples are never fetched with AudioUnitRender.
    var callback = AURenderCallbackStruct(inputProc: { ref, _, time, _, frames, _ in
        Unmanaged<Record>.fromOpaque(ref).takeUnretainedValue().add(frames, time.pointee.mHostTime)
        return noErr
    }, inputProcRefCon: Unmanaged.passUnretained(record).toOpaque())
    AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &callback,
                         UInt32(MemoryLayout<AURenderCallbackStruct>.size))
    let name = "AUHAL, \(asked) frames"
    print("\n  initialize: \(AudioUnitInitialize(unit))")
    step("\(name): INITIALIZED, NOT STARTED for \(Int(idle)) s. Is the orange dot off?")
    try await Task.sleep(for: .seconds(idle))
    step("\(name): STARTED for 3 s.")
    let t = mach_absolute_time()
    let status = AudioOutputUnitStart(unit)
    print("  start returned \(status) after \(show(ms(mach_absolute_time()) - ms(t)))")
    try await Task.sleep(for: .seconds(3))
    AudioOutputUnitStop(unit)
    record.report(name, started: t, rate: rate)
    AudioUnitUninitialize(unit)
    AudioComponentInstanceDispose(unit)
    withExtendedLifetime(record) {}
}

try await engineCase("tap (today)", sink: false, idle: 5)
try await engineCase("sink node", sink: true, idle: 45)
try await engineCase("sink node, output changed while it waited", sink: true, idle: 20, change: true)
try await halCase(frames: 512, idle: 5)
try await halCase(frames: 128, idle: 5)
step("done")
