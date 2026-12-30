import XCTest
@testable import DeckHID

final class InputReportQueueTests: XCTestCase {
    private func after(_ seconds: TimeInterval, _ body: @escaping @Sendable () -> Void) {
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: body)
    }

    func testReportsArriveInOrder() throws {
        let q = InputReportQueue()
        q.push([1]); q.push([2])
        XCTAssertEqual(try q.next(timeoutMs: 0), [1])
        XCTAssertEqual(try q.next(timeoutMs: 0), [2])
        XCTAssertNil(try q.next(timeoutMs: 0))
    }

    func testWaitTimesOut() throws {
        let start = Date()
        XCTAssertNil(try InputReportQueue().next(timeoutMs: 100))
        let waited = Date().timeIntervalSince(start)
        XCTAssertGreaterThan(waited, 0.09)
        XCTAssertLessThan(waited, 1)
    }

    func testReportInterruptAndEndWakeAWait() throws {
        let q = InputReportQueue()
        let start = Date()
        after(0.05) { q.push([7]) }
        XCTAssertEqual(try q.next(timeoutMs: 5_000), [7])
        after(0.05) { q.interrupt() }
        XCTAssertNil(try q.next(timeoutMs: 5_000))
        after(0.05) { q.end() }
        XCTAssertThrowsError(try q.next(timeoutMs: 5_000)) { XCTAssertEqual($0 as? HIDError, .disconnected) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testInterruptBetweenWaitsIsRememberedOnce() throws {
        let q = InputReportQueue()
        q.interrupt()
        let start = Date()
        XCTAssertNil(try q.next(timeoutMs: 5_000))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        let second = Date()
        XCTAssertNil(try q.next(timeoutMs: 100))
        XCTAssertGreaterThan(Date().timeIntervalSince(second), 0.09)
    }

    /// A key released just before unplugging must still be seen.
    func testQueuedReportsSurviveTheEnd() throws {
        let q = InputReportQueue()
        q.push([1])
        q.end()
        q.push([2])
        XCTAssertEqual(try q.next(timeoutMs: 0), [1])
        XCTAssertThrowsError(try q.next(timeoutMs: 0))
        XCTAssertTrue(q.isEnded)
    }

    func testFullQueueDropsTheOldest() throws {
        let q = InputReportQueue()
        for i in 0...InputReportQueue.capacity { q.push([UInt8(i)]) }
        XCTAssertEqual(try q.next(timeoutMs: 0), [1])
        var last: [UInt8]?
        while let r = try q.next(timeoutMs: 0) { last = r }
        XCTAssertEqual(last, [UInt8(InputReportQueue.capacity)])
    }

    func testManyThreadsLoseNothing() throws {
        let q = InputReportQueue()
        let done = DispatchSemaphore(value: 0)
        let room = DispatchSemaphore(value: InputReportQueue.capacity / 2)
        DispatchQueue.global().async {
            DispatchQueue.concurrentPerform(iterations: 2_000) { i in
                room.wait()
                q.push([UInt8(i % 251)])
                if i % 7 == 0 { q.interrupt() }
            }
            done.signal()
        }
        var count = 0
        let deadline = Date().addingTimeInterval(20)
        while count < 2_000, Date() < deadline {
            if try q.next(timeoutMs: 100) != nil { count += 1; room.signal() }
        }
        XCTAssertEqual(count, 2_000)
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
    }
}

#if os(macOS)
/// These only read the device registry. They never open a device.
final class MacHIDTransportTests: XCTestCase {
    func testEnumerateFiltersVendorAndIsRepeatable() throws {
        let t = MacHIDTransport()
        let all = try t.enumerate(vendorID: 0)
        for info in all { XCTAssertNotNil(UInt64(info.path)) }
        for vendor in Set(all.map(\.vendorID)) where vendor != 0 {
            let some = try t.enumerate(vendorID: vendor)
            XCTAssertFalse(some.isEmpty)
            XCTAssertTrue(some.allSatisfy { $0.vendorID == vendor })
        }
    }

    func testOpenRefusesBadPaths() {
        let t = MacHIDTransport()
        for path in ["", "abc", "-1", "18446744073709551615"] {
            let info = HIDDeviceInfo(path: path, vendorID: 0x0fd9, productID: 0x0063)
            XCTAssertThrowsError(try t.open(info)) { XCTAssertEqual(($0 as? HIDError)?.code, "E_HID_OPEN") }
        }
    }

    /// A path that now belongs to something else must not be opened.
    func testOpenRefusesAnUnexpectedDevice() throws {
        let t = MacHIDTransport()
        guard var info = try t.enumerate(vendorID: 0).first else { throw XCTSkip("no HID device on this Mac") }
        info.vendorID = 0x0fd9
        info.productID = 0xffff
        XCTAssertThrowsError(try t.open(info)) { XCTAssertEqual(($0 as? HIDError)?.code, "E_HID_OPEN") }
    }
}
#endif
