#if os(Linux)
import Foundation
import CHIDAPI

/// Real HID transport backed by the vendored HIDAPI (IOHIDManager on macOS, hidraw on Linux).
///
/// ⚠️ UNVERIFIED ON HARDWARE. macOS may or may not show an Input Monitoring prompt for this
/// device class; Linux needs a udev rule for /dev/hidraw access (see docs/linux-udev.md).
public final class HIDAPITransport: HIDTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var initialized = false

    public init() {}

    /// HIDAPI opens devices exclusively by default on macOS. That is kept on purpose, so other deck
    /// software and DeckMini can't both draw on the keys (HARDWARE_TESTS.md HW-DET-6).
    private func ensureInit() throws {
        lock.lock(); defer { lock.unlock() }
        if initialized { return }
        guard hid_init() == 0 else { throw HIDError.initFailed(Self.errorString(nil)) }
        initialized = true
    }

    public func enumerate(vendorID: UInt16) throws -> [HIDDeviceInfo] {
        try ensureInit()
        guard let head = hid_enumerate(vendorID, 0) else { return [] }
        defer { hid_free_enumeration(head) }
        var out: [HIDDeviceInfo] = []
        var cur: UnsafeMutablePointer<hid_device_info>? = head
        while let d = cur {
            let info = d.pointee
            out.append(HIDDeviceInfo(
                path: info.path.map { String(cString: $0) } ?? "",
                vendorID: info.vendor_id,
                productID: info.product_id,
                serialNumber: Self.wideString(info.serial_number),
                productName: Self.wideString(info.product_string),
                usagePage: info.usage_page,
                usage: info.usage))
            cur = info.next
        }
        return out
    }

    public func open(_ info: HIDDeviceInfo) throws -> any HIDDeviceHandle {
        try ensureInit()
        guard let dev = hid_open_path(info.path) else {
            throw HIDError.openFailed(Self.errorString(nil))
        }
        return HIDAPIHandle(device: dev)
    }

    static func wideString(_ p: UnsafeMutablePointer<wchar_t>?) -> String? {
        guard let p else { return nil }
        var scalars = String.UnicodeScalarView()
        var i = 0
        while p[i] != 0 {
            if let s = Unicode.Scalar(UInt32(bitPattern: Int32(p[i]))) { scalars.append(s) }
            i += 1
        }
        return String(scalars)
    }

    static func errorString(_ dev: OpaquePointer?) -> String {
        wideString(UnsafeMutablePointer(mutating: hid_error(dev))) ?? "unknown HIDAPI error"
    }
}

final class HIDAPIHandle: HIDDeviceHandle {
    private var device: OpaquePointer?

    init(device: OpaquePointer) {
        self.device = device
        #if os(macOS)
        pending.initialize(to: 0)
        #endif
    }
    #if os(macOS)
    // Stable storage shared with the interrupting thread under HIDAPI's mutex.
    private let pending = UnsafeMutablePointer<Int32>.allocate(capacity: 1)
    #endif

    deinit {
        close()
        #if os(macOS)
        pending.deallocate()
        #endif
    }

    private func dev() throws -> OpaquePointer {
        guard let device else { throw HIDError.disconnected }
        return device
    }

    func write(_ report: [UInt8]) throws {
        let d = try dev()
        let n = report.withUnsafeBufferPointer { hid_write(d, $0.baseAddress, $0.count) }
        if n < 0 { throw HIDError.writeFailed(HIDAPITransport.errorString(d)) }
    }

    func read(maxLength: Int, timeoutMs: Int32) throws -> [UInt8] {
        let d = try dev()
        var buf = [UInt8](repeating: 0, count: maxLength)
        #if os(macOS)
        let error = deckmini_wait_for_input(d, pending, timeoutMs)
        guard error == 0 else { throw HIDError.readFailed("Wait error \(error)") }
        let timeout: Int32 = 0
        #else
        let timeout = timeoutMs
        #endif
        let n = buf.withUnsafeMutableBufferPointer { hid_read_timeout(d, $0.baseAddress, $0.count, timeout) }
        if n < 0 { throw HIDError.readFailed(HIDAPITransport.errorString(d)) }
        return Array(buf.prefix(Int(n)))
    }

    func sendFeatureReport(_ report: [UInt8]) throws {
        let d = try dev()
        let n = report.withUnsafeBufferPointer { hid_send_feature_report(d, $0.baseAddress, $0.count) }
        if n < 0 { throw HIDError.featureReportFailed(HIDAPITransport.errorString(d)) }
    }

    func getFeatureReport(id: UInt8, length: Int) throws -> [UInt8] {
        let d = try dev()
        var buf = [UInt8](repeating: 0, count: length)
        buf[0] = id
        let n = buf.withUnsafeMutableBufferPointer { hid_get_feature_report(d, $0.baseAddress, $0.count) }
        if n < 0 { throw HIDError.featureReportFailed(HIDAPITransport.errorString(d)) }
        return Array(buf.prefix(Int(n)))
    }

    func close() {
        if let device { hid_close(device) }
        device = nil
    }
}

#if os(macOS)
extension HIDAPIHandle: InterruptibleHIDRead {
    func interruptRead() {
        if let device { deckmini_interrupt_wait(device, pending) }
    }
}
#endif
#endif
