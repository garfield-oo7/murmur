import Accelerate
import Foundation
import Synchronization

/// Microphone loudness for the pill's bars, written from the engine's tap and read
/// by the pill every frame. 0 = silence, 1 = loud speech.
nonisolated final class LevelMeter: Sendable {
    private struct State {
        var level: Float = 0
        var peakDB: Float = -160
        var lastLoud: ContinuousClock.Instant?, last: ContinuousClock.Instant?
    }
    private let state = Mutex(State())

    var level: Float { state.withLock { $0.level } }
    /// Loudest RMS seen since the last reset, in dBFS. For the log: tells "mic heard
    /// nothing" apart from "speech not recognized".
    var peakDB: Float { state.withLock { $0.peakDB } }

    /// Time between the last buffer within 20 dB of the loudest and the last buffer, to one buffer (0.1 s).
    var quietAtEnd: Duration? { state.withLock { s in s.lastLoud.flatMap { loud in s.last.map { $0 - loud } } } }

    func reset() { state.withLock { $0 = State() } }

    /// Settings slider, 0…1 (default 0.5). Higher = bars react to quieter sound.
    static let sensitivityKey = "waveformSensitivity"

    /// The dBFS that maps to empty bars; full bars are 35 dB above it. Speech on a
    /// laptop mic sits around -45…-15 dBFS, which sensitivity 0.5 (-50 dB) covers.
    private static func floorDB() -> Float {
        let sensitivity = MurmurPreferences.shared.object(forKey: sensitivityKey) as? Double ?? 0.5
        return Float(-35 - 30 * sensitivity) // 0 → -35 dB, 1 → -65 dB
    }

    func record(rms: Float) {
        let db = 20 * log10(max(rms, 1e-7))
        let target = min(max((db - Self.floorDB()) / 35, 0), 1)
        state.withLock {
            $0.peakDB = max($0.peakDB, db)
            $0.last = .now
            if db >= $0.peakDB - 20 { $0.lastLoud = $0.last }
            // Fast attack, slower release, so bars jump with syllables and fall gently.
            $0.level = target > $0.level ? target : $0.level * 0.82 + target * 0.18
        }
    }

    func record(samples: UnsafePointer<Float>, count: Int) {
        guard count > 0 else { return }
        var rms: Float = 0
        vDSP_rmsqv(samples, 1, &rms, vDSP_Length(count))
        record(rms: rms)
    }
}
