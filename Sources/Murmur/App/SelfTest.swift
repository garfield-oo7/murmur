import Foundation

extension AppDelegate {
    /// `open Murmur.app --args --test-dictation 4 [--test-audio file.wav] [--test-no-insert] [--test-no-live] [--test-keep-history]`
    /// records for 4 s as if the hotkey were held, so dictation can be checked without
    /// pressing keys. The words are typed as they are spoken unless `--test-no-live`.
    func runSelfTestIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--test-dictation"), i + 1 < args.count,
              let seconds = Double(args[i + 1]) else { return }
        let dictation = model.dictation
        dictation.logsTranscripts = true
        dictation.history.isRecording = args.contains("--test-keep-history")
        dictation.insertsText = !args.contains("--test-no-insert")
        dictation.typesLive = !args.contains("--test-no-live")
        if let j = args.firstIndex(of: "--test-audio"), j + 1 < args.count {
            dictation.testAudio = URL(fileURLWithPath: args[j + 1])
        }
        var repeats = 1
        if let k = args.firstIndex(of: "--test-repeat"), k + 1 < args.count { repeats = Int(args[k + 1]) ?? 1 }
        var restartAfter: Double?
        if let r = args.firstIndex(of: "--test-restart"), r + 1 < args.count { restartAfter = Double(args[r + 1]) }
        Task {
            try? await Task.sleep(for: .seconds(6)) // let launch prep (model, vocabulary) finish
            for i in 0..<repeats {
                if i > 0 { try? await Task.sleep(for: .seconds(20)) }
                dictation.keyDown()
                if let restartAfter {
                    try? await Task.sleep(for: .seconds(restartAfter))
                    dictation.restart()
                    try? await Task.sleep(for: .seconds(max(0, seconds - restartAfter)))
                } else {
                    try? await Task.sleep(for: .seconds(seconds))
                }
                dictation.keyUp()
            }
            try? await Task.sleep(for: .seconds(8)) // let the last one finish
            SingleInstance.quitAndRelaunchNormally()
        }
    }
}
