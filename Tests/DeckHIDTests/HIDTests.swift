import XCTest
@testable import DeckHID
@testable import DeckCore

final class ProtocolTests: XCTestCase {
    func testModels() {
        for pid: UInt16 in [0x0063, 0x0090, 0x00b3, 0x00b8] {
            XCTAssertNotNil(StreamDeckMiniProtocol.model(vendorID: 0x0fd9, productID: pid))
        }
        XCTAssertNil(StreamDeckMiniProtocol.model(vendorID: 0x0fd9, productID: 0x0060), "original Stream Deck is not a Mini")
        XCTAssertNil(StreamDeckMiniProtocol.model(vendorID: 0x1234, productID: 0x0063))
    }

    func testParseKeyStates() {
        XCTAssertEqual(StreamDeckMiniProtocol.parseKeyStates([0x01, 0, 1, 0, 0, 0, 1]), [false, true, false, false, false, true])
        XCTAssertNil(StreamDeckMiniProtocol.parseKeyStates([0x02, 0, 0, 0, 0, 0, 0]))
        XCTAssertNil(StreamDeckMiniProtocol.parseKeyStates([0x01, 0, 0]))
    }

    func testFeatureReports() {
        let b = StreamDeckMiniProtocol.brightnessReport(percent: 150)
        XCTAssertEqual(b.count, 17)
        XCTAssertEqual(Array(b.prefix(6)), [0x05, 0x55, 0xAA, 0xD1, 0x01, 100])
        XCTAssertEqual(Array(StreamDeckMiniProtocol.resetReport().prefix(2)), [0x0B, 0x63])
        XCTAssertEqual(StreamDeckMiniProtocol.parseFeatureString([3, 0, 0, 0, 0] + Array("AB12".utf8) + [0, 0]), "AB12")
    }

    func testImageReportsSplitAndPad() {
        let image = [UInt8](repeating: 0xAB, count: 19_254) // 80×80 BMP size
        let reports = StreamDeckMiniProtocol.imageReports(key: 4, encodedImage: image)
        XCTAssertEqual(reports.count, 20) // ceil(19254 / 1008)
        for (i, r) in reports.enumerated() {
            XCTAssertEqual(r.count, 1024)
            XCTAssertEqual(r[0], 0x02); XCTAssertEqual(r[1], 0x01)
            XCTAssertEqual(Int(r[2]), i, "page index is 0-based")
            XCTAssertEqual(r[4], i == reports.count - 1 ? 1 : 0)
            XCTAssertEqual(r[5], 5, "key index is 1-based")
        }
        let payload = reports.flatMap { $0[16...] }
        XCTAssertEqual(Array(payload.prefix(image.count)), image)
        XCTAssertTrue(payload.dropFirst(image.count).allSatisfy { $0 == 0 })
    }

    func testBMPEncoding() {
        var img = RGBImage(width: 2, height: 2)
        img.pixels = [255, 0, 0,  0, 255, 0,   // top row: red, green
                      0, 0, 255,  255, 255, 255] // bottom row: blue, white
        let bmp = KeyImageEncoder.bmp24(img)
        XCTAssertEqual(Array(bmp.prefix(2)), [0x42, 0x4D])
        XCTAssertEqual(bmp.count, 54 + 2 * 8) // rows padded to 8 bytes
        // First stored row is the bottom row, BGR: blue, white
        XCTAssertEqual(Array(bmp[54..<60]), [255, 0, 0, 255, 255, 255])
        XCTAssertEqual(Array(bmp[62..<68]), [0, 0, 255, 0, 255, 0])
    }

    func testRotationAndFlip() {
        // 2×1 image [A B] rotated 90° CCW becomes 1×2 column [B; A]
        let img = RGBImage(width: 2, height: 1, pixels: [1, 1, 1, 2, 2, 2])
        let r = img.rotatedCCW(90)
        XCTAssertEqual(r.width, 1); XCTAssertEqual(r.height, 2)
        XCTAssertEqual(r.pixel(0, 0).0, 2); XCTAssertEqual(r.pixel(0, 1).0, 1)
        XCTAssertEqual(img.rotatedCCW(360), img)
        XCTAssertEqual(img.flipped(horizontal: true, vertical: false).pixel(0, 0).0, 2)
    }

    func testMiniOrientationIsTranspose() {
        // Rotate 90° CCW then vertical flip == transpose. Pixel (x,y) moves to (y,x).
        var img = RGBImage(width: 80, height: 80)
        let i = (3 * 80 + 10) * 3 // (x=10, y=3)
        img.pixels[i] = 200
        let oriented = img.rotatedCCW(StreamDeckMiniProtocol.imageRotationCCW)
            .flipped(horizontal: StreamDeckMiniProtocol.imageFlipHorizontal, vertical: StreamDeckMiniProtocol.imageFlipVertical)
        XCTAssertEqual(oriented.pixel(3, 10).0, 200)
        XCTAssertEqual(KeyImageEncoder.encodeForMini(img).count, 19_254)
    }
}

final class MockTransportTests: XCTestCase {
    final class EventSink: @unchecked Sendable {
        private let lock = NSLock()
        private var _events: [DeckDeviceService.Event] = []
        var events: [DeckDeviceService.Event] { lock.withLock { _events } }
        func append(_ e: DeckDeviceService.Event) { lock.withLock { _events.append(e) } }
    }

    func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return condition()
    }

    func testEnumerateFiltersVendor() throws {
        let t = MockHIDTransport()
        XCTAssertTrue(try t.enumerate(vendorID: 0x0fd9).isEmpty)
        t.attach()
        XCTAssertEqual(try t.enumerate(vendorID: 0x0fd9).count, 1)
        XCTAssertTrue(try t.enumerate(vendorID: 0x1111).isEmpty)
    }

    func testServiceConnectsAndReportsKeys() throws {
        let t = MockHIDTransport()
        t.attach()
        let sink = EventSink()
        let svc = DeckDeviceService(transport: t, pollInterval: 0.05) { sink.append($0) }
        svc.start()
        defer { svc.stop() }
        XCTAssertTrue(waitUntil { svc.state.isConnected })
        let h = try XCTUnwrap(t.handle())
        XCTAssertTrue(waitUntil { h.featureReports.contains { $0.prefix(2) == [0x0B, 0x63] } }, "reset sent")
        XCTAssertTrue(waitUntil { h.featureReports.contains { $0.first == 0x05 } }, "brightness sent")

        t.pressKey(2)
        t.releaseKey(2)
        XCTAssertTrue(waitUntil { sink.events.contains(.keyUp(2)) })
        let keyEvents = sink.events.filter { if case .stateChanged = $0 { return false } else { return true } }
        XCTAssertEqual(keyEvents, [.keyDown(2), .keyUp(2)])
    }

    func testIdleWaitWakesForBrightnessInputAndStop() throws {
        let t = MockHIDTransport()
        t.attach()
        let sink = EventSink()
        let svc = DeckDeviceService(transport: t) { sink.append($0) }
        svc.start()
        defer { svc.stop() }
        XCTAssertTrue(waitUntil { svc.state.isConnected })
        let h = try XCTUnwrap(t.handle())
        XCTAssertTrue(waitUntil { h.featureReports.count >= 2 })
        Thread.sleep(forTimeInterval: 0.08)
        svc.setBrightness(35)
        XCTAssertTrue(waitUntil(0.5) { h.featureReports.last == StreamDeckMiniProtocol.brightnessReport(percent: 35) })
        XCTAssertTrue(h.writtenReports.isEmpty)
        t.pressKey(2)
        t.releaseKey(2)
        XCTAssertTrue(waitUntil(0.5) { sink.events.contains(.keyUp(2)) })
        let start = Date()
        svc.stop()
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
        XCTAssertTrue(h.isClosed)
    }

    func testLatestBrightnessSurvivesReconnect() throws {
        let t = MockHIDTransport()
        t.attach()
        let svc = DeckDeviceService(transport: t, pollInterval: 0.02) { _ in }
        svc.start()
        defer { svc.stop() }
        XCTAssertTrue(waitUntil { svc.state.isConnected })
        t.detach()
        XCTAssertTrue(waitUntil { svc.state == .searching })
        for level in stride(from: 0, through: 85, by: 5) { svc.setBrightness(level) }
        t.attach()
        XCTAssertTrue(waitUntil {
            t.handle()?.featureReports.last == StreamDeckMiniProtocol.brightnessReport(percent: 85)
        })
    }

    func testServiceWritesImages() throws {
        let t = MockHIDTransport()
        t.attach()
        let svc = DeckDeviceService(transport: t, pollInterval: 0.05) { _ in }
        svc.start()
        defer { svc.stop() }
        XCTAssertTrue(waitUntil { svc.state.isConnected })
        svc.setKeyImage(5, RGBImage(width: 80, height: 80, fill: (255, 0, 0)))
        let h = try XCTUnwrap(t.handle())
        XCTAssertTrue(waitUntil(0.5) { h.imageReports(forKey: 5).count == 20 })
        XCTAssertEqual(h.imageReports(forKey: 5).last?[4], 1)
    }

    func testReconnectAfterUnplug() throws {
        let t = MockHIDTransport()
        let sink = EventSink()
        let svc = DeckDeviceService(transport: t, pollInterval: 0.05) { sink.append($0) }
        svc.start()
        defer { svc.stop() }
        XCTAssertTrue(waitUntil { svc.state == .searching })
        t.attach()
        XCTAssertTrue(waitUntil { svc.state.isConnected })
        t.pressKey(1)
        XCTAssertTrue(waitUntil { sink.events.contains(.keyDown(1)) })
        t.detach()
        XCTAssertTrue(waitUntil { svc.state == .searching })
        XCTAssertTrue(sink.events.contains(.keyUp(1)), "held keys released on disconnect")
        t.attach()
        XCTAssertTrue(waitUntil { svc.state.isConnected })
        XCTAssertEqual(t.openCount, 2)
    }

    func testNeverOpensAKeyboardWithTheDecksIDs() {
        let t = MockHIDTransport()
        var keyboard = MockHIDTransport.simulatedMini(serial: "KEYBOARD")
        t.attach(keyboard) // consumer-control entry…
        keyboard.usagePage = 0x01; keyboard.usage = 0x06
        t.attachExtraEntry(keyboard) // …and a keyboard entry for the same device
        let svc = DeckDeviceService(transport: t, pollInterval: 0.02) { _ in }
        svc.start()
        defer { svc.stop() }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(t.openCount, 0)
        t.attach()
        XCTAssertTrue(waitUntil { svc.state.isConnected }, "a real deck next to it still connects")
    }

    func testBrokenDeviceDoesNotBlockOthersAndErrorClears() {
        let t = MockHIDTransport()
        let bad = MockHIDTransport.simulatedMini(serial: "BAD")
        t.attach(bad)
        t.breakDevice(path: bad.path)
        let svc = DeckDeviceService(transport: t, pollInterval: 0.02) { _ in }
        svc.start()
        defer { svc.stop() }
        XCTAssertTrue(waitUntil { svc.state == .error(code: "E_HID_OPEN") })
        t.detach(path: bad.path)
        XCTAssertTrue(waitUntil { svc.state == .searching })
        t.attach(bad)
        t.attach()
        XCTAssertTrue(waitUntil { svc.state.isConnected })
    }

    func testStopClosesDevice() throws {
        let t = MockHIDTransport()
        t.attach()
        let svc = DeckDeviceService(transport: t, pollInterval: 0.05) { _ in }
        svc.start()
        XCTAssertTrue(waitUntil { svc.state.isConnected })
        let h = try XCTUnwrap(t.handle())
        svc.stop()
        XCTAssertTrue(h.isClosed)
        XCTAssertEqual(svc.state, .stopped)
    }
}
