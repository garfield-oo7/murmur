import Foundation
import Synchronization

/// Carries mono samples from Core Audio's realtime thread to an ordinary one. The realtime side
/// only copies and signals: no lock, no allocation.
nonisolated final class SampleRing: @unchecked Sendable {
    /// Power of two; 5.5 s at 48 kHz.
    private static let capacity = 1 << 18
    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
    private let written = Atomic<Int>(0)
    private let taken = Atomic<Int>(0)
    private let first = Atomic<UInt64>(0)
    private let end = Atomic<UInt64>(0)
    private let dropped = Atomic<Int>(0)
    private let closed = Atomic<Bool>(false)
    private let ready = DispatchSemaphore(value: 0)
    /// Reading thread only: the last time handed over.
    private var reported: UInt64 = 0

    deinit { samples.deallocate() }

    /// Host time of the first sample ever written.
    var firstHostTime: UInt64 { first.load(ordering: .acquiring) }
    /// Samples thrown away because the reader fell more than the capacity behind.
    var droppedCount: Int { dropped.load(ordering: .relaxed) }

    /// Realtime thread only. Refused once closed, so the reader's end is final.
    func write(_ source: UnsafePointer<Float>, count: Int, hostTime: UInt64, endHostTime: UInt64) {
        guard !closed.load(ordering: .acquiring) else { return }
        let at = written.load(ordering: .relaxed)
        guard count > 0, at + count - taken.load(ordering: .acquiring) <= Self.capacity else {
            dropped.add(max(count, 0), ordering: .relaxed)
            return
        }
        if at == 0 { first.store(hostTime, ordering: .releasing) }
        let start = at & (Self.capacity - 1)
        let head = min(count, Self.capacity - start)
        (samples + start).update(from: source, count: head)
        samples.update(from: source + head, count: count - head)
        written.store(at + count, ordering: .releasing)
        // After the samples, so whoever reads this time finds everything before it in the ring.
        end.store(endHostTime, ordering: .releasing)
        ready.signal()
    }

    func close() {
        closed.store(true, ordering: .releasing)
        ready.signal()
    }

    /// Waits for samples and hands over all there are, in order, with the host time they reach.
    /// `through` is 0 when unknown yet; it then follows, with no samples if none came since.
    /// False once the ring is closed and empty. One reading thread only.
    func read(_ body: (_ samples: UnsafePointer<Float>, _ count: Int, _ through: UInt64) -> Void) -> Bool {
        while true {
            let isClosed = closed.load(ordering: .acquiring)
            let through = end.load(ordering: .acquiring)
            let at = taken.load(ordering: .relaxed)
            let count = written.load(ordering: .acquiring) - at
            if count > 0 {
                let start = at & (Self.capacity - 1)
                let head = min(count, Self.capacity - start)
                // The time belongs to the last piece: the drain must not end before it is handed over.
                reported = through
                body(samples + start, head, head == count ? through : 0)
                if head < count { body(samples, count - head, through) }
                taken.store(at + count, ordering: .releasing)
                return true
            }
            // Its samples went out in the last round, before the audio thread had stored the time.
            if through != reported {
                reported = through
                body(samples, 0, through)
                return true
            }
            if isClosed { return false }
            ready.wait()
        }
    }
}
