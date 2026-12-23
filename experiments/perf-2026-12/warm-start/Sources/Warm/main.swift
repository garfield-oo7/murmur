import Foundation

// What keeping things warm saves, measured without a microphone. See run.sh.
//
//   Warm recognizers --clip WAV [--path warm|prebuilt|started] [--reps 5] [--idle 0] [--chunk 0.1] [--seconds 4] [--spare]
//   Warm memory --clip WAV
//   Warm service-death --clip WAV       kills this tool's own speech service while a pair waits
//   Warm audio [--reps 3] [--gap 2]     silence to the default output: a proxy for the mic's start
//   Warm tap                            silence to the default output: tap sizes against the IO cycle
//   Warm devices                        reads device properties, starts nothing

var args = Array(CommandLine.arguments.dropFirst())
let mode = args.isEmpty ? "" : args.removeFirst()
var flags: [String: String] = [:]
while !args.isEmpty {
    let key = args.removeFirst()
    guard key.hasPrefix("--") else { fail("unexpected \(key)") }
    if key == "--spare" { flags[key] = "1"; continue }
    guard !args.isEmpty else { fail("\(key) needs a value") }
    flags[key] = args.removeFirst()
}
func number(_ key: String, _ fallback: Double) -> Double { flags[key].flatMap(Double.init) ?? fallback }
func clip() throws -> Clip {
    guard let path = flags["--clip"] else { fail("--clip is required") }
    return try Clip(path, seconds: number("--seconds", 4))
}

do {
    switch mode {
    case "recognizers":
        try await recognizers(path: flags["--path"] ?? "warm", clip: clip(), reps: Int(number("--reps", 5)),
                              idle: number("--idle", 0), chunk: number("--chunk", 0.1), spare: flags["--spare"] != nil)
    case "memory": try await memory(clip: clip())
    case "service-death": try await serviceDeath(clip: clip())
    case "audio": try await engineStart(reps: Int(number("--reps", 3)), gap: number("--gap", 2))
    case "tap": try await tapSizes()
    case "devices": emit(deviceFacts(input: true)); emit(deviceFacts(input: false)); runningAudioProcesses().forEach(emit)
    default: fail("modes: recognizers, memory, service-death, audio, tap, devices")
    }
} catch { fail("\(error)") }
