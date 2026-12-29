import XCTest
@testable import DeckCore

final class URLValidationTests: XCTestCase {
    func ok(_ s: String) -> Bool { if case .success = URLPolicy.parse(s) { return true } else { return false } }

    func testAllowedSchemes() {
        XCTAssertTrue(ok("https://example.com"))
        XCTAssertTrue(ok("http://example.com/path?q=1"))
        XCTAssertTrue(ok("mailto:someone@example.com"))
        XCTAssertTrue(ok("example.com"), "bare host gets https://")
        XCTAssertEqual(try URLPolicy.parse("example.com").get().absoluteString, "https://example.com")
    }

    func testRejectedSchemes() {
        for s in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,hi", "ftp://example.com",
                  "ssh://host", "x-apple.systempreferences:", "vnc://host", "smb://host/share", "applescript://x"] {
            XCTAssertFalse(ok(s), s)
        }
        if case .failure(let e) = URLPolicy.parse("FILE:///tmp") { XCTAssertEqual(e.code, "E_URL_SCHEME") } else { XCTFail() }
    }

    func testRejectsCredentialsMissingHostAndEmpty() {
        XCTAssertEqual(URLPolicy.parse("https://user:pw@example.com"), .failure(.urlContainsCredentials))
        XCTAssertEqual(URLPolicy.parse("   "), .failure(.urlEmpty))
        XCTAssertEqual(URLPolicy.parse("https://"), .failure(.urlMissingHost))
        XCTAssertEqual(URLPolicy.parse("https://e.com/" + String(repeating: "a", count: 3000)), .failure(.urlTooLong))
    }

    func appErr(bundleIdentifier: String?, path: String?) -> ActionValidationError? {
        if case .failure(let e) = ApplicationPolicy.validate(bundleIdentifier: bundleIdentifier, path: path) { return e }
        return nil
    }

    func testApplicationPolicy() {
        XCTAssertNoThrow(try ApplicationPolicy.validate(bundleIdentifier: "com.apple.Safari", path: nil).get())
        XCTAssertNoThrow(try ApplicationPolicy.validate(bundleIdentifier: nil, path: "/Applications/Safari.app").get())
        XCTAssertNoThrow(try ApplicationPolicy.validate(bundleIdentifier: nil, path: "/Applications/Safari.app/").get())
        XCTAssertEqual(appErr(bundleIdentifier: nil, path: nil), .appMissingIdentifier)
        XCTAssertEqual(appErr(bundleIdentifier: nil, path: "/bin/sh"), .appPathNotAppBundle)
        XCTAssertEqual(appErr(bundleIdentifier: nil, path: "/usr/local/bin/script.sh"), .appPathNotAppBundle)
        XCTAssertEqual(appErr(bundleIdentifier: nil, path: "Safari.app"), .appPathNotAbsolute)
        XCTAssertEqual(appErr(bundleIdentifier: nil, path: "/Applications/../bin/x.app"), .appPathTraversal)
        XCTAssertEqual(appErr(bundleIdentifier: "com.evil; rm -rf", path: nil), .appBundleIdentifierInvalid)
    }
}

final class LoggingTests: XCTestCase {
    func testURLRedaction() {
        XCTAssertEqual(LogRedactor.redact(URL(string: "https://user:pw@example.com/a/b?token=secret&x=1#frag")!),
                       "https://example.com/<redacted>")
        XCTAssertEqual(LogRedactor.redact(URL(string: "https://example.com/path")!), "https://example.com/<redacted>")
        XCTAssertEqual(LogRedactor.redact(URL(string: "https://example.com/")!), "https://example.com")
        XCTAssertFalse(LogRedactor.redact(URL(string: "https://hooks.example.com/services/T0/SECRET")!).contains("SECRET"))
        XCTAssertEqual(LogRedactor.redact(URL(string: "mailto:alice@example.com?subject=hi")!), "mailto:<redacted>")
        XCTAssertFalse(LogRedactor.redact(URL(string: "https://e.com/?api_key=abc123")!).contains("abc123"))
    }

    func testPathRedaction() {
        XCTAssertEqual(LogRedactor.redactPath("/var/fakehome/Applications/X.app", home: "/var/fakehome"), "~/Applications/X.app")
        XCTAssertEqual(LogRedactor.redactPath("/Applications/X.app", home: "/var/fakehome"), "/Applications/X.app")
    }

    func testJSONLFormatAndStableFields() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deckmini-log-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let logger = DeckLogger(directory: dir, appVersion: "1.2.3")
        logger.log(.info, .action, "open_url", ["slot": 2, "result": "ok", "duration_ms": 12, "url": .url(URL(string: "https://x.com/?t=1")!)])
        logger.log(.debug, .action, "ignored_below_min_level")
        logger.flush()
        let lines = try String(contentsOf: logger.currentFile, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 1)
        let obj = try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as! [String: Any]
        XCTAssertEqual(obj["event"] as? String, "open_url")
        XCTAssertEqual(obj["category"] as? String, "action")
        XCTAssertEqual(obj["level"] as? String, "info")
        XCTAssertEqual(obj["slot"] as? Int, 2)
        XCTAssertEqual(obj["app_version"] as? String, "1.2.3")
        XCTAssertEqual(obj["schema_version"] as? Int, DeckConfig.currentVersion)
        XCTAssertEqual(obj["url"] as? String, "https://x.com/<redacted>")
        XCTAssertNotNil(obj["ts"] as? String)
    }

    func testFieldsCannotOverrideCoreKeys() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deckmini-log-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let logger = DeckLogger(directory: dir, appVersion: "1")
        logger.log(.info, .app, "real", ["event": "spoofed"])
        logger.flush()
        let line = try String(contentsOf: logger.currentFile, encoding: .utf8)
        XCTAssertTrue(line.contains("\"event\":\"real\""))
    }

    func testRotationAndRetention() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deckmini-log-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        var opts = DeckLogger.Options()
        opts.maxFileBytes = 1_000
        opts.retainedFiles = 3
        let logger = DeckLogger(directory: dir, appVersion: "1", options: opts)
        for i in 0..<200 { logger.log(.info, .app, "line", ["i": .int(i), "pad": .string(String(repeating: "x", count: 50))]) }
        let files = logger.logFiles()
        XCTAssertEqual(files.count, 4, "current + 3 retained")
        for f in files {
            let size = try FileManager.default.attributesOfItem(atPath: f.path)[.size] as! Int
            XCTAssertLessThanOrEqual(size, 1_000 + 300)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("deckmini.4.jsonl").path))
    }
}

final class DiagnosticsTests: XCTestCase {
    func testBundleFileName() {
        var comps = DateComponents()
        comps.year = 2026; comps.month = 12; comps.day = 6; comps.hour = 18; comps.minute = 5; comps.second = 9
        comps.timeZone = TimeZone(identifier: "UTC")
        let date = Calendar(identifier: .gregorian).date(from: comps)!
        XCTAssertEqual(DiagnosticsInfo.bundleFileName(date: date, timeZone: TimeZone(identifier: "UTC")!), "DeckMini-logs-20261206-180509.zip")
    }

    func testCRC32KnownValue() {
        XCTAssertEqual(CRC32.checksum(Data("123456789".utf8)), 0xCBF43926)
    }

    func testZipStructure() throws {
        var zip = ZipWriter()
        zip.add(name: "a.txt", data: Data("hello".utf8))
        zip.add(name: "logs/b.jsonl", data: Data("{}\n".utf8))
        let data = zip.finish()
        XCTAssertEqual(Array(data.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        // End of central directory record is the last 22 bytes.
        let eocd = Array(data.suffix(22))
        XCTAssertEqual(Array(eocd.prefix(4)), [0x50, 0x4B, 0x05, 0x06])
        XCTAssertEqual(Int(eocd[10]) | Int(eocd[11]) << 8, 2, "two entries")
    }

    func testDiagnosticsJSONKeys() throws {
        let info = DiagnosticsInfo(appVersion: "1", osVersion: "macOS 14", architecture: "arm64",
                                   deviceConnection: "searching", hidCapability: "hidapi", permissionState: ["input_monitoring": "unknown"],
                                   microphoneStatus: "live", protocolVerifiedOnHardware: false)
        let obj = try JSONSerialization.jsonObject(with: info.jsonData()) as! [String: Any]
        for key in ["app_version", "os_version", "architecture", "config_schema_version", "device_connection",
                    "hid_capability", "permission_state", "protocol_verified_on_hardware"] {
            XCTAssertNotNil(obj[key], key)
        }
    }
}
