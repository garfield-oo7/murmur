import CoreAudio
import Darwin
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(2)
}

func ms(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant = .now) -> Double {
    (((to - from) / .milliseconds(1)) * 100).rounded() / 100
}

func r2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

/// One JSON object per line.
func emit(_ row: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes])
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

/// A thread-safe append-only list (results arrive on several tasks and audio threads).
final class Bag<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    init(capacity: Int = 0) { items.reserveCapacity(capacity) }
    func add(_ item: T) { lock.withLock { items.append(item) } }
    var all: [T] { lock.withLock { items } }
}

// MARK: Host clock

private let timebase: mach_timebase_info_data_t = {
    var t = mach_timebase_info_data_t()
    mach_timebase_info(&t)
    return t
}()
func hostMs(_ ticks: UInt64) -> Double { Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e6 }

// MARK: Memory

/// phys_footprint and neural footprint in MB, CPU time and wakeups since launch; nil if the kernel refuses.
func footprint(_ pid: pid_t) -> (mb: Double, neuralMB: Double, cpuMs: Double, wakeups: Int)? {
    var info = rusage_info_v6()
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
    }
    guard status == 0 else { return nil }
    return (r2(Double(info.ri_phys_footprint) / 1_048_576), r2(Double(info.ri_neural_footprint) / 1_048_576),
            r2(hostMs(info.ri_user_time + info.ri_system_time)), Int(info.ri_pkg_idle_wkups + info.ri_interrupt_wkups))
}

/// The XPC services launchd runs for this process alone, so other apps' speech services
/// (Murmur's own included) are never counted.
func ownServices() -> [(name: String, pid: pid_t)] {
    let p = Process()
    p.executableURL = URL(filePath: "/bin/launchctl")
    p.arguments = ["print", "pid/\(getpid())"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return [] }
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    // "<pid>  <status>  <service name>"
    return text.split(separator: "\n").compactMap { line in
        let f = line.split(whereSeparator: \.isWhitespace)
        guard f.count == 3, let pid = pid_t(f[0]), pid > 0, f[2].contains(".") else { return nil }
        return (String(f[2]), pid)
    }
}

// MARK: Microphone guard

private func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
}

func defaultDevice(input: Bool) -> AudioDeviceID {
    uint32(AudioObjectID(kAudioObjectSystemObject),
           input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice) ?? 0
}

/// Whether Core Audio says this process has an active input stream. Must always be false here.
func thisProcessRecords() -> Bool {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                             mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var pid = getpid()
    var object = AudioObjectID(0)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid,
                                     &size, &object) == noErr, object != 0 else { return false }
    return uint32(object, kAudioProcessPropertyIsRunningInput) == 1
}

/// Stops the tool at once if anything it did made this process record.
func assertNotRecording() {
    if thisProcessRecords() { fail("this process has an active input stream; stopping") }
}

/// Static properties read from the HAL. Nothing is started.
func deviceFacts(input: Bool) -> [String: Any] {
    let id = defaultDevice(input: input)
    let scope = input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
    var range = AudioValueRange()
    var size = UInt32(MemoryLayout<AudioValueRange>.size)
    var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyBufferFrameSizeRange, mScope: scope,
                                             mElement: kAudioObjectPropertyElementMain)
    let hasRange = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &range) == noErr
    var rate = 0.0
    size = UInt32(MemoryLayout<Double>.size)
    address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal,
                                         mElement: kAudioObjectPropertyElementMain)
    _ = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate)
    return ["mode": "devices", "direction": input ? "input" : "output", "rate": rate,
            "bufferFrames": uint32(id, kAudioDevicePropertyBufferFrameSize, scope) as Any,
            "minFrames": hasRange ? range.mMinimum : -1, "maxFrames": hasRange ? range.mMaximum : -1,
            "safetyOffset": uint32(id, kAudioDevicePropertySafetyOffset, scope) as Any,
            "latency": uint32(id, kAudioDevicePropertyLatency, scope) as Any,
            "runningSomewhere": uint32(id, kAudioDevicePropertyDeviceIsRunningSomewhere) as Any,
            "thisProcessRecords": thisProcessRecords()]
}

/// Which processes have an active input or output stream right now, by bundle ID (read only).
func runningAudioProcesses() -> [[String: Any]] {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                             mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    let system = AudioObjectID(kAudioObjectSystemObject)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.compactMap { id in
        let (i, o) = (uint32(id, kAudioProcessPropertyIsRunningInput) == 1, uint32(id, kAudioProcessPropertyIsRunningOutput) == 1)
        guard i || o else { return nil }
        return ["mode": "devices", "process": Int(uint32(id, kAudioProcessPropertyPID) ?? 0), "input": i, "output": o]
    }
}
