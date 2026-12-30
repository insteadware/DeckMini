import Foundation

/// In-memory HID transport for tests and for developing without hardware.
///
/// - `attach`/`detach` simulate plugging the device in and out.
/// - `pressKey`/`releaseKey` queue input reports in the Mini's (unverified) format.
/// - Everything written is recorded for inspection.
public final class MockHIDTransport: HIDTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var devices: [HIDDeviceInfo] = []
    private var handles: [String: MockHIDHandle] = [:]
    public private(set) var openCount = 0
    private var brokenPaths: Set<String> = []

    /// Make opening this device fail, as a faulty or busy one would.
    public func breakDevice(path: String) { lock.lock(); brokenPaths.insert(path); lock.unlock() }

    public init() {}

    /// A default simulated Stream Deck Mini (PID 0x0063).
    public static func simulatedMini(productID: UInt16 = 0x0063, serial: String = "MOCK0001") -> HIDDeviceInfo {
        HIDDeviceInfo(path: "mock://\(serial)", vendorID: StreamDeckMiniProtocol.vendorID, productID: productID,
                      serialNumber: serial, productName: "Stream Deck Mini (mock)", usagePage: 0x0C, usage: 0x01)
    }

    public func attach(_ info: HIDDeviceInfo = MockHIDTransport.simulatedMini()) {
        lock.lock(); defer { lock.unlock() }
        devices.removeAll { $0.path == info.path }
        devices.append(info)
    }

    /// A second enumeration entry for an attached device (transports list one per usage).
    public func attachExtraEntry(_ info: HIDDeviceInfo) { lock.lock(); devices.append(info); lock.unlock() }

    public func detach(path: String = MockHIDTransport.simulatedMini().path) {
        lock.lock()
        devices.removeAll { $0.path == path }
        let h = handles.removeValue(forKey: path)
        lock.unlock()
        h?.simulateDisconnect()
    }

    public func handle(path: String = MockHIDTransport.simulatedMini().path) -> MockHIDHandle? {
        lock.lock(); defer { lock.unlock() }
        return handles[path]
    }

    public func enumerate(vendorID: UInt16) throws -> [HIDDeviceInfo] {
        lock.lock(); defer { lock.unlock() }
        return devices.filter { $0.vendorID == vendorID }
    }

    public func open(_ info: HIDDeviceInfo) throws -> any HIDDeviceHandle {
        lock.lock(); defer { lock.unlock() }
        guard devices.contains(info) else { throw HIDError.openFailed("mock device not attached") }
        guard !brokenPaths.contains(info.path) else { throw HIDError.openFailed("mock device broken") }
        let h = MockHIDHandle(info: info)
        handles[info.path] = h
        openCount += 1
        return h
    }

    // Convenience input simulation on the currently open handle.
    public func pressKey(_ key: Int) { handle()?.setKey(key, pressed: true) }
    public func releaseKey(_ key: Int) { handle()?.setKey(key, pressed: false) }
}

public final class MockHIDHandle: HIDDeviceHandle, InterruptibleHIDRead, @unchecked Sendable {
    public let info: HIDDeviceInfo
    private let lock = NSLock()
    private let inputAvailable = DispatchSemaphore(value: 0)
    private var inputQueue: [[UInt8]] = []
    private var keyState = [UInt8](repeating: 0, count: StreamDeckMiniProtocol.keyCount)
    private var disconnected = false
    public private(set) var isClosed = false
    private var outputs: [[UInt8]] = []
    private var features: [[UInt8]] = []
    public var writtenReports: [[UInt8]] { lock.withLock { outputs } }
    public var featureReports: [[UInt8]] { lock.withLock { features } }
    public var featureResponses: [UInt8: [UInt8]] = [
        StreamDeckMiniProtocol.serialReportID: [0x03, 0, 0, 0, 0] + Array("MOCK0001".utf8),
        0x04: [0x04, 0, 0, 0, 0] + Array("0.0.0-mock".utf8),
    ]

    init(info: HIDDeviceInfo) { self.info = info }

    public func setKey(_ key: Int, pressed: Bool) {
        lock.lock()
        keyState[key] = pressed ? 1 : 0
        inputQueue.append([StreamDeckMiniProtocol.inputReportID] + keyState)
        lock.unlock()
        inputAvailable.signal()
    }

    public func enqueueRawInput(_ report: [UInt8]) {
        lock.lock(); inputQueue.append(report); lock.unlock()
        inputAvailable.signal()
    }

    public func simulateDisconnect() {
        lock.lock(); disconnected = true; lock.unlock()
        inputAvailable.signal()
    }

    public func write(_ report: [UInt8]) throws {
        lock.lock(); defer { lock.unlock() }
        if disconnected { throw HIDError.disconnected }
        outputs.append(report)
    }

    func interruptRead() { inputAvailable.signal() }

    public func read(maxLength: Int, timeoutMs: Int32) throws -> [UInt8] {
        _ = inputAvailable.wait(timeout: .now() + .milliseconds(Int(max(timeoutMs, 0))))
        lock.lock(); defer { lock.unlock() }
        if disconnected { throw HIDError.disconnected }
        guard !inputQueue.isEmpty else { return [] }
        return Array(inputQueue.removeFirst().prefix(maxLength))
    }

    public func sendFeatureReport(_ report: [UInt8]) throws {
        lock.lock(); defer { lock.unlock() }
        if disconnected { throw HIDError.disconnected }
        features.append(report)
    }

    public func getFeatureReport(id: UInt8, length: Int) throws -> [UInt8] {
        lock.lock(); defer { lock.unlock() }
        if disconnected { throw HIDError.disconnected }
        let r = featureResponses[id] ?? [id]
        return Array((r + [UInt8](repeating: 0, count: max(0, length - r.count))).prefix(length))
    }

    public func close() {
        lock.lock(); isClosed = true; lock.unlock()
    }

    /// Image reports written for `key`, in order.
    public func imageReports(forKey key: Int) -> [[UInt8]] {
        lock.lock(); defer { lock.unlock() }
        return outputs.filter { $0.count > 5 && $0[0] == 0x02 && $0[1] == 0x01 && Int($0[5]) == key + 1 }
    }

    public func clearRecorded() {
        lock.lock(); outputs.removeAll(); features.removeAll(); lock.unlock()
    }
}
