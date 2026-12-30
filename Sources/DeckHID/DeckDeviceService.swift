import Foundation
import DeckCore

/// Owns the connection to one Stream Deck Mini on a dedicated background thread.
///
/// - Polls for a device every `reconnectPollInterval` seconds while disconnected.
/// - While connected, alternates between flushing queued writes and a blocking read,
///   so HID I/O never touches the main actor.
/// - Emits events through `onEvent` from the device thread; UI code must hop to the main actor.
///
/// ⚠️ Reconnect and sleep/wake behaviour is UNVERIFIED on hardware (HARDWARE_TESTS.md HW-RECON-*).
public final class DeckDeviceService: @unchecked Sendable {
    public struct DeviceIdentity: Equatable, Sendable {
        public var model: String
        public var productID: UInt16
        public var serial: String?
        public var firmware: String?
    }

    public enum ConnectionState: Equatable, Sendable {
        case stopped
        case searching
        case connected(DeviceIdentity)
        case error(code: String)

        public var isConnected: Bool { if case .connected = self { return true } else { return false } }
    }

    public enum Event: Equatable, Sendable {
        case stateChanged(ConnectionState)
        case keyDown(Int)
        case keyUp(Int)
    }

    private let transport: HIDTransport
    private let logger: DeckLogger?
    private let pollInterval: TimeInterval
    private let onEvent: @Sendable (Event) -> Void

    private let lock = NSLock()
    private var running = false
    private var thread: Thread?
    private let finished = DispatchSemaphore(value: 0)
    private let wake = DispatchSemaphore(value: 0)
    private var _state: ConnectionState = .stopped
    private var reader: (any InterruptibleHIDRead)?
    private var pendingImages: [Int: RGBImage] = [:]
    private var pendingBrightness: Int?
    private var lastBrightness: Int = 70

    public init(transport: HIDTransport, logger: DeckLogger? = nil,
                pollInterval: TimeInterval = StreamDeckMiniProtocol.reconnectPollInterval,
                onEvent: @escaping @Sendable (Event) -> Void) {
        self.transport = transport
        self.logger = logger
        self.pollInterval = pollInterval
        self.onEvent = onEvent
    }

    public var state: ConnectionState { lock.withLock { _state } }

    public func start() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        lock.unlock()
        let t = Thread { [weak self] in self?.runLoop() }
        t.name = "deckmini.hid"
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
    }

    /// Stops the loop and waits (bounded) for the device thread to close the device.
    public func stop() {
        lock.lock()
        guard running else { lock.unlock(); return }
        running = false
        reader?.interruptRead()
        lock.unlock()
        wake.signal()
        _ = finished.wait(timeout: .now() + 2)
        thread = nil
    }

    /// Queue an image for a key; only the latest image per key is sent.
    public func setKeyImage(_ key: Int, _ image: RGBImage) {
        guard (0..<StreamDeckMiniProtocol.keyCount).contains(key) else { return }
        lock.withLock {
            if pendingImages.isEmpty && pendingBrightness == nil { reader?.interruptRead() }
            pendingImages[key] = image
        }
    }

    public func setBrightness(_ percent: Int) {
        lock.withLock {
            if pendingImages.isEmpty && pendingBrightness == nil { reader?.interruptRead() }
            pendingBrightness = percent
            lastBrightness = percent
        }
    }

    // MARK: - Device thread

    private var isRunning: Bool { lock.withLock { running } }

    private func setState(_ s: ConnectionState) {
        let changed: Bool = lock.withLock {
            let c = _state != s
            _state = s
            return c
        }
        if changed { onEvent(.stateChanged(s)) }
    }

    private func runLoop() {
        setState(.searching)
        logger?.log(.info, .hid, "hid_loop_start")
        var lastSearchError: String?
        while isRunning {
            do {
                if let (handle, identity) = try findAndOpen() {
                    lastSearchError = nil
                    runConnected(handle: handle, identity: identity)
                    if isRunning { setState(.searching) }
                } else {
                    // Nothing plugged in: any earlier "device error" is over.
                    lastSearchError = nil
                    setState(.searching)
                }
            } catch {
                let code = (error as? HIDError)?.code ?? "E_HID_UNKNOWN"
                if lastSearchError != code {
                    logger?.log(.error, .hid, "hid_error", ["phase": "search", "error_code": .string(code)])
                    lastSearchError = code
                }
                setState(.error(code: code))
            }
            if isRunning { _ = wake.wait(timeout: .now() + pollInterval) }
        }
        setState(.stopped)
        logger?.log(.info, .hid, "hid_loop_stop")
        finished.signal()
    }

    private func findAndOpen() throws -> (any HIDDeviceHandle, DeviceIdentity)? {
        let candidates = try transport.enumerate(vendorID: StreamDeckMiniProtocol.vendorID)
        // Never open anything that also acts as a keyboard, keypad or mouse, whatever IDs it claims:
        // DeckMini has no business reading those, and macOS guards them with Input Monitoring.
        // Transports list one entry per usage, so every entry of a path has to be checked.
        let inputDevices = Set(candidates.filter { $0.usagePage == 0x01 && [0x02, 0x06, 0x07].contains($0.usage) }.map(\.path))
        var tried = Set<String>()
        var openError: (any Error)?
        for info in candidates where !inputDevices.contains(info.path) {
            guard let model = StreamDeckMiniProtocol.model(vendorID: info.vendorID, productID: info.productID) else { continue }
            guard tried.insert(info.path).inserted else { continue }
            let start = Date()
            let handle: any HIDDeviceHandle
            do { handle = try transport.open(info) } catch {
                openError = error // keep going: another deck may open fine
                continue
            }
            let serial = (try? handle.getFeatureReport(id: StreamDeckMiniProtocol.serialReportID, length: model.serialReportLength))
                .map(StreamDeckMiniProtocol.parseFeatureString) ?? info.serialNumber
            let firmware = (try? handle.getFeatureReport(id: model.firmwareReportID, length: StreamDeckMiniProtocol.featureReportLength))
                .map(StreamDeckMiniProtocol.parseFeatureString)
            let identity = DeviceIdentity(model: model.name, productID: model.productID,
                                          serial: serial?.isEmpty == false ? serial : nil,
                                          firmware: firmware?.isEmpty == false ? firmware : nil)
            logger?.log(.info, .device, "device_connect", [
                "model": .string(model.name),
                "product_id": .string(String(format: "0x%04x", model.productID)),
                // The system numbers each arrival. The same number after a reconnect means the deck never left.
                "arrival": .string(info.path),
                "firmware": .string(identity.firmware ?? "unknown"),
                "duration_ms": .int(Int(Date().timeIntervalSince(start) * 1000)),
                "protocol_verified": .bool(StreamDeckMiniProtocol.verifiedOnHardware),
            ])
            return (handle, identity)
        }
        if let openError { throw openError }
        return nil
    }

    private func runConnected(handle: any HIDDeviceHandle, identity: DeviceIdentity) {
        let interruptible = handle as? any InterruptibleHIDRead
        let timeout = interruptible == nil ? StreamDeckMiniProtocol.readTimeoutMs : StreamDeckMiniProtocol.idleReadTimeoutMs
        lock.withLock {
            reader = interruptible
            pendingBrightness = lastBrightness
        }
        defer {
            lock.withLock { reader = nil }
            handle.close()
        }
        do {
            try handle.sendFeatureReport(StreamDeckMiniProtocol.resetReport())
        } catch {
            logger?.log(.warning, .hid, "hid_error", ["phase": "reset", "error_code": .string((error as? HIDError)?.code ?? "E_HID_UNKNOWN")])
        }
        setState(.connected(identity))
        var keyStates = [Bool](repeating: false, count: StreamDeckMiniProtocol.keyCount)
        do {
            while isRunning {
                try flushPending(handle)
                let report = try handle.read(maxLength: 64, timeoutMs: timeout)
                guard !report.isEmpty, let states = StreamDeckMiniProtocol.parseKeyStates(report) else { continue }
                for (k, pressed) in states.enumerated() where pressed != keyStates[k] {
                    let logical = StreamDeckMiniProtocol.logicalKey(fromDeviceKey: k)
                    onEvent(pressed ? .keyDown(logical) : .keyUp(logical))
                }
                keyStates = states
            }
        } catch {
            let code = (error as? HIDError)?.code ?? "E_HID_UNKNOWN"
            logger?.log(.warning, .device, "device_disconnect", ["error_code": .string(code)])
            // Release any held keys so the app does not see a stuck press.
            for (k, pressed) in keyStates.enumerated() where pressed { onEvent(.keyUp(StreamDeckMiniProtocol.logicalKey(fromDeviceKey: k))) }
            return
        }
        logger?.log(.info, .device, "device_disconnect", ["reason": "stopped"])
    }

    private func flushPending(_ handle: any HIDDeviceHandle) throws {
        let (images, brightness): ([Int: RGBImage], Int?) = lock.withLock {
            let i = pendingImages, b = pendingBrightness
            pendingImages.removeAll()
            pendingBrightness = nil
            return (i, b)
        }
        if let brightness {
            try handle.sendFeatureReport(StreamDeckMiniProtocol.brightnessReport(percent: brightness))
        }
        for key in images.keys.sorted() {
            let encoded = KeyImageEncoder.encodeForMini(images[key]!)
            for report in StreamDeckMiniProtocol.imageReports(key: key, encodedImage: encoded) {
                try handle.write(report)
            }
        }
    }
}
