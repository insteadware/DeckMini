import Foundation

/// A JSON scalar for structured log fields.
public enum LogValue: Sendable, Equatable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)

    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }

    var jsonObject: Any {
        switch self {
        case .string(let s): return s
        case .int(let i): return i
        case .double(let d): return d
        case .bool(let b): return b
        }
    }
}

public enum LogLevel: String, Sendable, Comparable, CaseIterable {
    case debug, info, warning, error
    private var rank: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (a: LogLevel, b: LogLevel) -> Bool { a.rank < b.rank }
}

public enum LogCategory: String, Sendable {
    case app, config, device, hid, navigation, action, microphone, permission, diagnostics
}

/// Local-only JSONL logger with size-based rotation.
///
/// Each line: `{"ts":…,"level":…,"category":…,"event":…,"app_version":…,"schema_version":…, …fields}`.
/// Logs are never uploaded. URL fields must be passed through `LogRedactor` (the `url` helper does this).
public final class DeckLogger: @unchecked Sendable {
    public struct Options: Sendable {
        public var maxFileBytes: Int = 5 * 1024 * 1024
        public var retainedFiles: Int = 5
        public var minimumLevel: LogLevel = .info
        public var mirrorToStderr: Bool = false
        public init() {}
    }

    public let directory: URL
    public let appVersion: String
    public let options: Options
    public static let baseName = "deckmini"
    public var currentFile: URL { directory.appendingPathComponent("\(Self.baseName).jsonl") }

    private let queue = DispatchQueue(label: "deckmini.logger")
    private var handle: FileHandle?
    private var currentSize = 0
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public init(directory: URL, appVersion: String, options: Options = Options()) {
        self.directory = directory
        self.appVersion = appVersion
        self.options = options
    }

    deinit { try? handle?.close() }

    public func log(_ level: LogLevel, _ category: LogCategory, _ event: String, _ fields: [String: LogValue] = [:]) {
        guard level >= options.minimumLevel else { return }
        let now = Date()
        queue.async { [self] in
            var obj: [String: Any] = [
                "ts": formatter.string(from: now),
                "level": level.rawValue,
                "category": category.rawValue,
                "event": event,
                "app_version": appVersion,
                "schema_version": DeckConfig.currentVersion,
            ]
            for (k, v) in fields where obj[k] == nil { obj[k] = v.jsonObject }
            guard var data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
            data.append(0x0A)
            write(data)
            if options.mirrorToStderr { FileHandle.standardError.write(data) }
        }
    }

    /// Blocks until queued log lines are written. Used by tests and before collecting logs.
    public func flush() {
        queue.sync { try? handle?.synchronize() }
    }

    /// All existing log files, newest first.
    public func logFiles() -> [URL] {
        flush()
        var files = [currentFile]
        for i in 1...max(options.retainedFiles, 1) {
            files.append(directory.appendingPathComponent("\(Self.baseName).\(i).jsonl"))
        }
        return files.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - Private (queue only)

    private func write(_ data: Data) {
        if handle == nil { openHandle() }
        if currentSize + data.count > options.maxFileBytes, currentSize > 0 {
            rotate()
        }
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
            currentSize += data.count
        } catch {
            self.handle = nil
        }
    }

    private func openHandle() {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: currentFile.path) {
            fm.createFile(atPath: currentFile.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = try? FileHandle(forWritingTo: currentFile)
        currentSize = Int((try? handle?.seekToEnd()) ?? 0)
    }

    private func rotate() {
        try? handle?.close()
        handle = nil
        let fm = FileManager.default
        let keep = max(options.retainedFiles, 1)
        let oldest = directory.appendingPathComponent("\(Self.baseName).\(keep).jsonl")
        try? fm.removeItem(at: oldest)
        if keep > 1 {
            for i in stride(from: keep - 1, through: 1, by: -1) {
                let src = directory.appendingPathComponent("\(Self.baseName).\(i).jsonl")
                let dst = directory.appendingPathComponent("\(Self.baseName).\(i + 1).jsonl")
                if fm.fileExists(atPath: src.path) { try? fm.moveItem(at: src, to: dst) }
            }
        }
        try? fm.moveItem(at: currentFile, to: directory.appendingPathComponent("\(Self.baseName).1.jsonl"))
        openHandle()
    }
}

extension LogValue {
    /// A URL reduced to its scheme and host (see `LogRedactor`).
    public static func url(_ url: URL) -> LogValue { .string(LogRedactor.redact(url)) }
}

/// Redaction helpers. Logs must never contain full query strings, tokens or credentials.
public enum LogRedactor {
    /// Only the scheme and host are kept: paths can hold secrets too (webhooks, private share links).
    /// `https://user:pw@example.com/a/b?token=x#frag` → `https://example.com/<redacted>`
    public static func redact(_ url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? "unknown"
        guard scheme == "http" || scheme == "https" else { return "\(scheme):<redacted>" }
        let hasMore = !(url.path.isEmpty || url.path == "/") || url.query != nil || url.fragment != nil
        return "\(scheme)://\(url.host ?? "")" + (hasMore ? "/<redacted>" : "")
    }

    /// Replace the user's home directory prefix with `~` to avoid logging the account name.
    public static func redactPath(_ path: String, home: String = NSHomeDirectory()) -> String {
        guard !home.isEmpty, path.hasPrefix(home) else { return path }
        return "~" + path.dropFirst(home.count)
    }
}
