import Foundation

/// Contents of `diagnostics.json` in a log bundle. Contains no config contents, URLs or user data.
public struct DiagnosticsInfo: Codable, Sendable, Equatable {
    public var generatedAt: String
    public var appVersion: String
    public var osVersion: String
    public var architecture: String
    public var configSchemaVersion: Int
    public var deviceConnection: String
    public var deviceModel: String?
    public var deviceFirmware: String?
    public var hidCapability: String
    public var permissionState: [String: String]
    public var microphoneStatus: String
    public var protocolVerifiedOnHardware: Bool
    public var notes: [String]

    public init(generatedAt: Date = Date(), appVersion: String, osVersion: String, architecture: String,
                configSchemaVersion: Int = DeckConfig.currentVersion, deviceConnection: String,
                deviceModel: String? = nil, deviceFirmware: String? = nil, hidCapability: String,
                permissionState: [String: String], microphoneStatus: String,
                protocolVerifiedOnHardware: Bool, notes: [String] = []) {
        let f = ISO8601DateFormatter()
        self.generatedAt = f.string(from: generatedAt)
        self.appVersion = appVersion
        self.osVersion = osVersion
        self.architecture = architecture
        self.configSchemaVersion = configSchemaVersion
        self.deviceConnection = deviceConnection
        self.deviceModel = deviceModel
        self.deviceFirmware = deviceFirmware
        self.hidCapability = hidCapability
        self.permissionState = permissionState
        self.microphoneStatus = microphoneStatus
        self.protocolVerifiedOnHardware = protocolVerifiedOnHardware
        self.notes = notes
    }

    public func jsonData() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.keyEncodingStrategy = .convertToSnakeCase
        return try enc.encode(self)
    }

    public static var currentArchitecture: String {
        #if _ptrauth(_arm64e)
        return "arm64e" // with pointer authentication
        #elseif arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    public static var currentOSVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        #if os(macOS)
        let name = "macOS"
        #else
        let name = "Linux"
        #endif
        return "\(name) \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// `DeckMini-logs-YYYYMMDD-HHMMSS.zip` in local time.
    public static func bundleFileName(date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyyMMdd-HHmmss"
        return "DeckMini-logs-\(f.string(from: date)).zip"
    }
}

/// Builds a log bundle zip in-process (no shell tools such as `zip` or `ditto` are executed).
public enum DiagnosticsBundle {
    public static func write(to destination: URL, logFiles: [URL], diagnostics: DiagnosticsInfo) throws {
        var zip = ZipWriter()
        try zip.add(name: "diagnostics.json", data: diagnostics.jsonData())
        for file in logFiles {
            let data = try Data(contentsOf: file)
            zip.add(name: "logs/" + file.lastPathComponent, data: data)
        }
        try zip.finish().write(to: destination, options: [.atomic])
    }
}

/// Minimal ZIP writer (store method, no compression). Enough for local log bundles
/// and readable by Finder/Archive Utility, `unzip`, and every common tool.
public struct ZipWriter {
    private var body = Data()
    private var central = Data()
    private var count: UInt16 = 0

    public init() {}

    public mutating func add(name: String, data: Data, date: Date = Date()) {
        let nameData = Data(name.utf8)
        let crc = CRC32.checksum(data)
        let (dosTime, dosDate) = Self.dosDateTime(date)
        let offset = UInt32(body.count)

        var local = Data()
        local.le32(0x04034b50)
        local.le16(20)          // version needed
        local.le16(0x0800)      // flags: UTF-8 names
        local.le16(0)           // method: store
        local.le16(dosTime); local.le16(dosDate)
        local.le32(crc)
        local.le32(UInt32(data.count)); local.le32(UInt32(data.count))
        local.le16(UInt16(nameData.count)); local.le16(0)
        local.append(nameData)
        body.append(local)
        body.append(data)

        var c = Data()
        c.le32(0x02014b50)
        c.le16(0x0314)          // made by: UNIX, v2.0
        c.le16(20); c.le16(0x0800); c.le16(0)
        c.le16(dosTime); c.le16(dosDate)
        c.le32(crc)
        c.le32(UInt32(data.count)); c.le32(UInt32(data.count))
        c.le16(UInt16(nameData.count)); c.le16(0); c.le16(0)
        c.le16(0); c.le16(0)
        c.le32(UInt32(0o100644) << 16) // external attrs: regular file 0644
        c.le32(offset)
        c.append(nameData)
        central.append(c)
        count += 1
    }

    public func finish() -> Data {
        var out = body
        let cdOffset = UInt32(out.count)
        out.append(central)
        out.le32(0x06054b50)
        out.le16(0); out.le16(0)
        out.le16(count); out.le16(count)
        out.le32(UInt32(central.count))
        out.le32(cdOffset)
        out.le16(0)
        return out
    }

    static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents(in: .current, from: date)
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        let date = UInt16(max((c.year ?? 1980) - 1980, 0) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, date)
    }
}

public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for b in data { crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFFFFFF
    }
}

extension Data {
    mutating func le16(_ v: UInt16) { append(UInt8(v & 0xFF)); append(UInt8(v >> 8)) }
    mutating func le32(_ v: UInt32) { for i in 0..<4 { append(UInt8((v >> (8 * UInt32(i))) & 0xFF)) } }
}
