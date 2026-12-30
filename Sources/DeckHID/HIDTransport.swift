import Foundation

/// A HID device as seen during enumeration.
public struct HIDDeviceInfo: Equatable, Hashable, Sendable {
    public var path: String
    public var vendorID: UInt16
    public var productID: UInt16
    public var serialNumber: String?
    public var productName: String?
    public var usagePage: UInt16
    public var usage: UInt16

    public init(path: String, vendorID: UInt16, productID: UInt16, serialNumber: String? = nil,
                productName: String? = nil, usagePage: UInt16 = 0, usage: UInt16 = 0) {
        self.path = path; self.vendorID = vendorID; self.productID = productID
        self.serialNumber = serialNumber; self.productName = productName
        self.usagePage = usagePage; self.usage = usage
    }
}

public enum HIDError: Error, Equatable, Sendable, CustomStringConvertible {
    case initFailed(String)
    case openFailed(String)
    case writeFailed(String)
    case readFailed(String)
    case featureReportFailed(String)
    case disconnected

    /// Stable codes for logs.
    public var code: String {
        switch self {
        case .initFailed: return "E_HID_INIT"
        case .openFailed: return "E_HID_OPEN"
        case .writeFailed: return "E_HID_WRITE"
        case .readFailed: return "E_HID_READ"
        case .featureReportFailed: return "E_HID_FEATURE"
        case .disconnected: return "E_HID_DISCONNECTED"
        }
    }

    public var description: String {
        switch self {
        case .initFailed(let s), .openFailed(let s), .writeFailed(let s), .readFailed(let s), .featureReportFailed(let s):
            return "\(code): \(s)"
        case .disconnected: return code
        }
    }
}

/// Low-level HID access. Implementations: `MacHIDTransport` (macOS), `HIDAPITransport` (Linux, until it has its own) and `MockHIDTransport` (tests/dev).
///
/// Threading: `DeckDeviceService` calls every method from its single device thread.
/// Implementations need not be reentrant but must be safe to use from a non-main thread.
public protocol HIDTransport: AnyObject, Sendable {
    func enumerate(vendorID: UInt16) throws -> [HIDDeviceInfo]
    func open(_ info: HIDDeviceInfo) throws -> any HIDDeviceHandle
}

/// Only this notification may be sent from another thread. The service lock
/// serializes it with deregistration before close. It must not perform device I/O.
protocol InterruptibleHIDRead: AnyObject {
    func interruptRead()
}

public protocol HIDDeviceHandle: AnyObject {
    /// Write an output report. The first byte is the report ID.
    func write(_ report: [UInt8]) throws
    /// Read one input report. Returns an empty array on timeout.
    func read(maxLength: Int, timeoutMs: Int32) throws -> [UInt8]
    /// Send a feature report. The first byte is the report ID.
    func sendFeatureReport(_ report: [UInt8]) throws
    /// Get a feature report. The returned buffer starts with the report ID.
    func getFeatureReport(id: UInt8, length: Int) throws -> [UInt8]
    func close()
}
