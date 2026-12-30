import Foundation

/// Input reports on their way from the system's callback to the device thread.
///
/// `push`, `interrupt` and `end` may be called from any thread. Only the device thread calls `next`.
final class InputReportQueue: @unchecked Sendable {
    /// Every report holds the state of all keys, so the oldest one matters least if nobody is reading.
    static let capacity = 64

    private let condition = NSCondition()
    private var reports: [[UInt8]] = []
    private var interrupted = false
    private var ended = false

    var isEnded: Bool { condition.withLock { ended } }

    func push(_ report: [UInt8]) {
        condition.withLock {
            guard !ended else { return }
            if reports.count == Self.capacity { reports.removeFirst() }
            reports.append(report)
            condition.signal()
        }
    }

    /// Makes the current or next wait return early. Remembered, so it can't be missed between waits.
    func interrupt() {
        condition.withLock {
            interrupted = true
            condition.signal()
        }
    }

    /// The device is gone or being closed. Reports that already arrived can still be read.
    func end() {
        condition.withLock {
            ended = true
            condition.broadcast()
        }
    }

    /// The next report, or nil after the timeout or an interruption. Throws once the queue has ended and is empty.
    func next(timeoutMs: Int32) throws -> [UInt8]? {
        let deadline = Date(timeIntervalSinceNow: Double(max(timeoutMs, 0)) / 1000)
        return try condition.withLock {
            while reports.isEmpty && !ended && !interrupted {
                if !condition.wait(until: deadline) { break }
            }
            interrupted = false
            if !reports.isEmpty { return reports.removeFirst() }
            if ended { throw HIDError.disconnected }
            return nil
        }
    }
}
