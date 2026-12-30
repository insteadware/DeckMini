#if os(macOS)
import Foundation
import IOKit
import IOKit.hid

/// Real HID transport for macOS, built directly on Apple's IOKit. No third-party code.
///
/// ⚠️ UNVERIFIED ON HARDWARE. See HARDWARE_TESTS.md (HW-DET, HW-IN, HW-RECON).
public final class MacHIDTransport: HIDTransport {
    public init() {}

    /// Reads the system's device registry. This opens nothing and needs no permission.
    /// Lists one entry per usage, so a device that is also a keyboard shows that. `vendorID` 0 means any.
    public func enumerate(vendorID: UInt16) throws -> [HIDDeviceInfo] {
        guard let matching = IOServiceMatching(kIOHIDDeviceKey) as NSMutableDictionary? else {
            throw HIDError.initFailed("no matching dictionary")
        }
        if vendorID != 0 { matching[kIOHIDVendorIDKey] = Int(vendorID) }
        var iterator: io_iterator_t = 0
        let result = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard result == kIOReturnSuccess else { throw HIDError.initFailed(Self.describe(result)) }
        defer { IOObjectRelease(iterator) }
        var found: [HIDDeviceInfo] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            found += Self.describeDevice(service)
        }
        return found
    }

    public func open(_ info: HIDDeviceInfo) throws -> any HIDDeviceHandle {
        guard let id = UInt64(info.path) else { throw HIDError.openFailed("invalid device path") }
        // The matching dictionary is consumed by the call.
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
        guard service != 0 else { throw HIDError.openFailed("device is gone") }
        defer { IOObjectRelease(service) }
        guard Self.describeDevice(service).contains(where: { $0.vendorID == info.vendorID && $0.productID == info.productID }) else {
            throw HIDError.openFailed("not the expected device")
        }
        guard let device = IOHIDDeviceCreate(kCFAllocatorDefault, service) else {
            throw HIDError.openFailed("could not create the device")
        }
        // Exclusive, so other deck software and DeckMini can't both draw on the keys (HW-DET-6).
        let result = IOHIDDeviceOpen(device, MacHIDSession.openOptions)
        guard result == kIOReturnSuccess else { throw HIDError.openFailed(Self.describe(result)) }
        return MacHIDHandle(session: MacHIDSession(openedDevice: device))
    }

    // MARK: - Registry

    private static func describeDevice(_ service: io_service_t) -> [HIDDeviceInfo] {
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(service, &id) == kIOReturnSuccess else { return [] }
        func property(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        func number(_ value: Any?) -> UInt16 { (value as? NSNumber).map { UInt16(truncatingIfNeeded: $0.intValue) } ?? 0 }

        let first = HIDDeviceInfo(
            path: String(id),
            vendorID: number(property(kIOHIDVendorIDKey)), productID: number(property(kIOHIDProductIDKey)),
            serialNumber: property(kIOHIDSerialNumberKey) as? String, productName: property(kIOHIDProductKey) as? String,
            usagePage: number(property(kIOHIDPrimaryUsagePageKey)), usage: number(property(kIOHIDPrimaryUsageKey)))
        var all = [first]
        for pair in property(kIOHIDDeviceUsagePairsKey) as? [[String: Any]] ?? [] {
            var info = first
            info.usagePage = number(pair[kIOHIDDeviceUsagePageKey])
            info.usage = number(pair[kIOHIDDeviceUsageKey])
            if !all.contains(info) { all.append(info) }
        }
        return all
    }

    static func describe(_ result: IOReturn) -> String {
        String(format: "0x%08X ", UInt32(bitPattern: result)) + String(cString: mach_error_string(result))
    }
}

/// One opened device and everything the system's callbacks use.
///
/// It keeps itself alive until macOS confirms the cancellation. Only then does it close the device
/// and free the report buffer, so a late callback never touches freed memory.
private final class MacHIDSession: @unchecked Sendable {
    static let openOptions = IOOptionBits(kIOHIDOptionsTypeSeizeDevice)

    let device: IOHIDDevice
    let input = InputReportQueue()
    private let buffer: UnsafeMutablePointer<UInt8>
    private let closed = DispatchSemaphore(value: 0)

    init(openedDevice: IOHIDDevice) {
        device = openedDevice
        let declared = (IOHIDDeviceGetProperty(device, kIOHIDMaxInputReportSizeKey as CFString) as? NSNumber)?.intValue ?? 0
        let size = min(max(declared, 64), 4096)
        buffer = .allocate(capacity: size)
        buffer.initialize(repeating: 0, count: size)

        // Balanced in the cancel handler.
        let context = Unmanaged.passRetained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, buffer, size, { context, result, _, _, _, report, length in
            guard let context, result == kIOReturnSuccess, length > 0 else { return }
            Unmanaged<MacHIDSession>.fromOpaque(context).takeUnretainedValue()
                .input.push(Array(UnsafeBufferPointer(start: report, count: length)))
        }, context)
        IOHIDDeviceRegisterRemovalCallback(device, { context, _, _ in
            guard let context else { return }
            Unmanaged<MacHIDSession>.fromOpaque(context).takeUnretainedValue().input.end()
        }, context)
        IOHIDDeviceSetDispatchQueue(device, DispatchQueue(label: "deckmini.hid.input", qos: .userInteractive))
        IOHIDDeviceSetCancelHandler(device) { [self] in
            IOHIDDeviceClose(device, Self.openOptions)
            buffer.deallocate()
            closed.signal()
            Unmanaged<MacHIDSession>.fromOpaque(context).release()
        }
        IOHIDDeviceActivate(device)
    }

    /// Call once. Waits for the close, so the device can be opened again right away. If macOS is slow
    /// to answer, the cancel handler still cleans up later.
    func close() {
        input.end()
        IOHIDDeviceCancel(device)
        _ = closed.wait(timeout: .now() + 1)
    }
}

final class MacHIDHandle: HIDDeviceHandle, InterruptibleHIDRead {
    private let session: MacHIDSession
    private var isClosed = false

    fileprivate init(session: MacHIDSession) { self.session = session }
    deinit { close() }

    func write(_ report: [UInt8]) throws {
        if let problem = try send(report, as: kIOHIDReportTypeOutput) { throw HIDError.writeFailed(problem) }
    }

    func sendFeatureReport(_ report: [UInt8]) throws {
        if let problem = try send(report, as: kIOHIDReportTypeFeature) { throw HIDError.featureReportFailed(problem) }
    }

    func getFeatureReport(id: UInt8, length: Int) throws -> [UInt8] {
        guard length > 0 else { throw HIDError.featureReportFailed("invalid length") }
        guard !session.input.isEnded else { throw HIDError.disconnected }
        var report = [UInt8](repeating: 0, count: length)
        report[0] = id
        var received: CFIndex = length
        let result = IOHIDDeviceGetReport(session.device, kIOHIDReportTypeFeature, CFIndex(id), &report, &received)
        guard result == kIOReturnSuccess else { throw HIDError.featureReportFailed(MacHIDTransport.describe(result)) }
        return Array(report.prefix(max(0, received)))
    }

    func read(maxLength: Int, timeoutMs: Int32) throws -> [UInt8] {
        Array(try session.input.next(timeoutMs: timeoutMs)?.prefix(maxLength) ?? [])
    }

    func interruptRead() { session.input.interrupt() }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        session.close()
    }

    /// Returns what went wrong, or nil. The first byte is the report ID, which every deck report has.
    private func send(_ report: [UInt8], as type: IOHIDReportType) throws -> String? {
        guard let id = report.first, id != 0 else { return "missing report ID" }
        guard !session.input.isEnded else { throw HIDError.disconnected }
        let result = IOHIDDeviceSetReport(session.device, type, CFIndex(id), report, report.count)
        return result == kIOReturnSuccess ? nil : MacHIDTransport.describe(result)
    }
}
#endif
