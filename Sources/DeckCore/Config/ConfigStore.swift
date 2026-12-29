import Foundation

/// Platform paths for config and logs. No other locations are written.
public struct AppPaths: Sendable, Equatable {
    public var configFile: URL
    public var logsDirectory: URL

    public var configDirectory: URL { configFile.deletingLastPathComponent() }
    public var backupFile: URL { configDirectory.appendingPathComponent("config.backup.json") }

    public init(configFile: URL, logsDirectory: URL) {
        self.configFile = configFile
        self.logsDirectory = logsDirectory
    }

    /// Default per-platform locations.
    /// - macOS: `~/Library/Application Support/DeckMini/config.json`, `~/Library/Logs/DeckMini/`
    /// - Linux: `$XDG_CONFIG_HOME/deckmini/config.json` (default `~/.config`),
    ///          `$XDG_STATE_HOME/deckmini/logs/` (default `~/.local/state`)
    public static func platformDefault(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                       environment: [String: String] = ProcessInfo.processInfo.environment) -> AppPaths {
        #if os(macOS)
        let lib = home.appendingPathComponent("Library")
        return AppPaths(
            configFile: lib.appendingPathComponent("Application Support/DeckMini/config.json"),
            logsDirectory: lib.appendingPathComponent("Logs/DeckMini", isDirectory: true))
        #else
        let configHome = environment["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".config")
        let stateHome = environment["XDG_STATE_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".local/state")
        return AppPaths(
            configFile: configHome.appendingPathComponent("deckmini/config.json"),
            logsDirectory: stateHome.appendingPathComponent("deckmini/logs", isDirectory: true))
        #endif
    }
}

public enum ConfigError: Error, Equatable, Sendable, CustomStringConvertible {
    case unreadable(String)
    case malformedJSON(String)
    case missingVersion
    case futureVersion(Int)
    case migrationFailed(from: Int, reason: String)
    case invalid([String])
    case writeFailed(String)

    public var code: String {
        switch self {
        case .unreadable: return "E_CFG_READ"
        case .malformedJSON: return "E_CFG_JSON"
        case .missingVersion: return "E_CFG_NO_VERSION"
        case .futureVersion: return "E_CFG_FUTURE_VERSION"
        case .migrationFailed: return "E_CFG_MIGRATION"
        case .invalid: return "E_CFG_INVALID"
        case .writeFailed: return "E_CFG_WRITE"
        }
    }

    public var description: String {
        switch self {
        case .unreadable(let s): return "Config unreadable: \(s)"
        case .malformedJSON(let s): return "Config is not valid JSON: \(s)"
        case .missingVersion: return "Config has no schema version"
        case .futureVersion(let v): return "Config version \(v) is newer than this app supports"
        case .migrationFailed(let v, let r): return "Migration from version \(v) failed: \(r)"
        case .invalid(let issues):
            // Shown in alerts, so a badly broken file must not produce a huge message.
            let more = issues.count > 5 ? "; and \(issues.count - 5) more" : ""
            return "Config failed validation: \(issues.prefix(5).joined(separator: "; "))\(more)"
        case .writeFailed(let s): return "Config write failed: \(s)"
        }
    }
}

/// Schema migrations operate on raw JSON objects so old shapes need no Swift types.
public enum ConfigMigrator {
    public typealias JSONObject = [String: Any]
    /// migrations[n] upgrades a version-n document to version n+1.
    /// `nonisolated(unsafe)`: an immutable `let` of pure closures; never mutated after init.
    nonisolated(unsafe) static let migrations: [Int: (inout JSONObject) throws -> Void] = [
        // v0 (pre-release draft): `root` held the root folder id and there was no `brightness`.
        0: { doc in
            if doc["rootFolderID"] == nil, let root = doc["root"] { doc["rootFolderID"] = root }
            doc.removeValue(forKey: "root")
            if doc["brightness"] == nil { doc["brightness"] = 70 }
        },
        // v1 → v2: Home becomes one page of six keys with no Back/page-toggle keys.
        // Home page 1 slots keep their physical keys (1,2,4,5). Home page 2 actions move to the
        // freed keys 0 and 3 if there are at most two of them; otherwise all of page 2 moves into
        // a new "More" folder placed on key 0. Nothing is dropped.
        1: { doc in
            guard let rootID = doc["rootFolderID"] as? String,
                  var folders = doc["folders"] as? [[String: Any]],
                  let ri = folders.firstIndex(where: { ($0["id"] as? String)?.lowercased() == rootID.lowercased() }),
                  let pages = folders[ri]["pages"] as? [[String: Any]], !pages.isEmpty
            else { throw ConfigError.migrationFailed(from: 1, reason: "root folder missing") }
            func slots(_ i: Int) -> [Any] {
                guard pages.indices.contains(i), let s = pages[i]["slots"] as? [Any] else { return [] }
                return s
            }
            func isEmpty(_ v: Any) -> Bool {
                if v is NSNull { return true }
                return (v as? [String: Any])?["type"] as? String == "empty"
            }
            let empty: [String: Any] = ["type": "empty"]
            var home = [Any](repeating: empty, count: 6)
            for (i, key) in [1, 2, 4, 5].enumerated() where slots(0).indices.contains(i) {
                home[key] = isEmpty(slots(0)[i]) ? empty : slots(0)[i]
            }
            let second = slots(1).filter { !isEmpty($0) }
            if second.count <= 2 {
                for (i, key) in [0, 3].enumerated() where second.indices.contains(i) { home[key] = second[i] }
            } else {
                let moreID = UUID().uuidString
                var moreSlots = slots(1).map { isEmpty($0) ? empty : $0 }
                while moreSlots.count < 4 { moreSlots.append(empty) }
                folders.append(["id": moreID, "name": "More",
                                "pages": [["slots": Array(moreSlots.prefix(4))], ["slots": [empty, empty, empty, empty]]]])
                home[0] = ["type": "open_folder", "folder": moreID]
            }
            folders[ri]["pages"] = [["slots": home]]
            doc["folders"] = folders
        },
        // v2 → v3: adds optional `profileDirectory` fields only. Nothing to convert; the version
        // bump stops older builds from loading (and silently dropping) profile choices.
        2: { _ in },
        // v3 → v4: adds an optional per-key `pressedIcon`. Nothing to convert; the version bump
        // stops older builds from loading (and silently dropping) the alternate icon.
        3: { _ in },
        // v4 → v5: adds an optional per-key `hold` action. Nothing to convert; the version bump
        // stops older builds from loading (and silently dropping) hold actions.
        4: { _ in },
        // v5 → v6: keys that open an app or link and have no hold action get the new default,
        // minimize. Other keys and existing hold actions are left alone.
        5: { doc in
            editOpeningKeys(&doc) { key in
                if key["hold"] == nil { key["hold"] = ["type": "minimize"] }
            }
        },
        // v6 → v7: keys still on the old default (hold = minimize) move to the new one: double tap =
        // minimize, hold = quit. Keys set to anything else, including no hold, are left alone.
        6: { doc in
            editOpeningKeys(&doc) { key in
                guard key["double"] == nil, (key["hold"] as? JSONObject)?["type"] as? String == "minimize" else { return }
                key["double"] = ["type": "minimize"]
                key["hold"] = ["type": "quit"]
            }
        },
        // v7 → v8: the double-tap time became a setting.
        7: { doc in
            if doc["doubleTapMs"] == nil { doc["doubleTapMs"] = DeckConfig.defaultDoubleTapMs }
        },
    ]

    /// Change every key whose tap opens an app or link.
    private static func editOpeningKeys(_ doc: inout JSONObject, _ edit: (inout JSONObject) -> Void) {
        guard var folders = doc["folders"] as? [JSONObject] else { return }
        for fi in folders.indices {
            guard var pages = folders[fi]["pages"] as? [JSONObject] else { continue }
            for pi in pages.indices {
                guard let slots = pages[pi]["slots"] as? [Any] else { continue }
                pages[pi]["slots"] = slots.map { slot -> Any in
                    guard var key = slot as? JSONObject,
                          ["open_url", "open_application"].contains(key["type"] as? String) else { return slot }
                    edit(&key)
                    return key
                }
            }
            folders[fi]["pages"] = pages
        }
        doc["folders"] = folders
    }

    /// Returns the migrated document and the list of versions it passed through.
    public static func migrate(_ input: JSONObject) throws -> (JSONObject, [Int]) {
        guard let version = input["version"] as? Int else { throw ConfigError.missingVersion }
        if version > DeckConfig.currentVersion { throw ConfigError.futureVersion(version) }
        var doc = input
        var steps: [Int] = []
        var v = version
        while v < DeckConfig.currentVersion {
            guard let step = migrations[v] else {
                throw ConfigError.migrationFailed(from: v, reason: "no migration registered")
            }
            do { try step(&doc) } catch { throw ConfigError.migrationFailed(from: v, reason: "\(error)") }
            v += 1
            doc["version"] = v
            steps.append(v)
        }
        return (doc, steps)
    }
}

/// Loads and saves the config with validation, migration, atomic writes and a backup copy.
public final class ConfigStore: @unchecked Sendable {
    /// Far above any real layout; stops a damaged file from exhausting memory.
    public static let maxFileBytes = 8 * 1024 * 1024
    public let paths: AppPaths
    private let logger: DeckLogger?
    private let fm = FileManager.default
    private let lock = NSLock()

    public init(paths: AppPaths, logger: DeckLogger? = nil) {
        self.paths = paths
        self.logger = logger
    }

    public struct LoadResult: Sendable {
        public var config: DeckConfig
        public var migratedFrom: Int?
        /// True if no file existed and a default was created.
        public var createdDefault: Bool
        /// Set if the primary file was bad and the backup (or a default) was used instead.
        public var recoveredFrom: ConfigError?
    }

    public static func decode(_ data: Data) throws -> (DeckConfig, Int?) {
        let obj: Any
        do { obj = try JSONSerialization.jsonObject(with: data) } catch {
            throw ConfigError.malformedJSON(error.localizedDescription)
        }
        guard let dict = obj as? [String: Any] else { throw ConfigError.malformedJSON("top level is not an object") }
        let original = dict["version"] as? Int
        let (migrated, steps) = try ConfigMigrator.migrate(dict)
        // JSON such as `-1e999` parses as -infinity, and writing that back raises an Objective-C
        // exception that Swift cannot catch.
        guard JSONSerialization.isValidJSONObject(migrated) else { throw ConfigError.malformedJSON("number out of range") }
        let migratedData = try JSONSerialization.data(withJSONObject: migrated)
        let config: DeckConfig
        do { config = try JSONDecoder().decode(DeckConfig.self, from: migratedData) } catch {
            throw ConfigError.malformedJSON("\(error)")
        }
        let issues = ConfigValidator.validate(config)
        if !issues.isEmpty { throw ConfigError.invalid(issues.map(\.description)) }
        return (config, steps.isEmpty ? nil : original)
    }

    public static func encode(_ config: DeckConfig) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(config)
    }

    /// Load config. Order: primary file → backup file → fresh default.
    /// A bad primary file is preserved as `config.corrupt-<ts>.json`, never silently deleted.
    public func load() -> LoadResult {
        lock.lock(); defer { lock.unlock() }
        let start = Date()
        guard fm.fileExists(atPath: paths.configFile.path) else {
            // Missing but backed up (e.g. a crash or full disk during recovery): use the backup,
            // otherwise the next save would replace it with the empty default.
            if let data = try? readData(paths.backupFile), let (cfg, _) = try? Self.decode(data) {
                try? writeUnlocked(cfg, backup: false)
                let err = ConfigError.unreadable("config.json is missing")
                logger?.log(.warning, .config, "config_recovered", ["source": "backup", "error_code": .string(err.code)])
                return LoadResult(config: cfg, migratedFrom: nil, createdDefault: false, recoveredFrom: err)
            }
            let cfg = DeckConfig.makeDefault()
            try? writeUnlocked(cfg, backup: false)
            logger?.log(.info, .config, "config_load", ["result": "created_default"])
            return LoadResult(config: cfg, migratedFrom: nil, createdDefault: true, recoveredFrom: nil)
        }
        do {
            let data = try readData(paths.configFile)
            let (cfg, from) = try Self.decode(data)
            if let from {
                logger?.log(.info, .config, "config_migrate", ["from_version": .int(from), "to_version": .int(cfg.version), "result": "ok"])
                try? writeUnlocked(cfg, backup: true)
            }
            logger?.log(.info, .config, "config_load", ["result": "ok", "duration_ms": .int(ms(since: start)), "folders": .int(cfg.folders.count)])
            return LoadResult(config: cfg, migratedFrom: from, createdDefault: false, recoveredFrom: nil)
        } catch {
            let cfgErr = (error as? ConfigError) ?? .unreadable("\(error)")
            logger?.log(.error, .config, "config_load", ["result": "failed", "error_code": .string(cfgErr.code)])
            quarantinePrimary()
            if let data = try? readData(paths.backupFile), let (cfg, _) = try? Self.decode(data) {
                try? writeUnlocked(cfg, backup: false)
                logger?.log(.warning, .config, "config_recovered", ["source": "backup", "error_code": .string(cfgErr.code)])
                return LoadResult(config: cfg, migratedFrom: nil, createdDefault: false, recoveredFrom: cfgErr)
            }
            let cfg = DeckConfig.makeDefault()
            try? writeUnlocked(cfg, backup: false)
            logger?.log(.warning, .config, "config_recovered", ["source": "default", "error_code": .string(cfgErr.code)])
            return LoadResult(config: cfg, migratedFrom: nil, createdDefault: true, recoveredFrom: cfgErr)
        }
    }

    /// Validate and atomically write. The previous file becomes `config.backup.json`.
    public func save(_ config: DeckConfig) throws {
        lock.lock(); defer { lock.unlock() }
        let issues = ConfigValidator.validate(config)
        guard issues.isEmpty else {
            logger?.log(.error, .config, "config_validate", ["result": "failed", "error_code": "E_CFG_INVALID", "issues": .int(issues.count)])
            throw ConfigError.invalid(issues.map(\.description))
        }
        try writeUnlocked(config, backup: true)
        logger?.log(.info, .config, "config_save", ["result": "ok"])
    }

    private func writeUnlocked(_ config: DeckConfig, backup: Bool) throws {
        do {
            try fm.createDirectory(at: paths.configDirectory, withIntermediateDirectories: true)
            let data = try Self.encode(config)
            if backup, fm.fileExists(atPath: paths.configFile.path) {
                // Copy (not move) so a valid primary always exists during the write.
                if fm.fileExists(atPath: paths.backupFile.path) { try fm.removeItem(at: paths.backupFile) }
                try fm.copyItem(at: paths.configFile, to: paths.backupFile)
            }
            // `.atomic` writes to a temp file in the same directory and renames over the target.
            try data.write(to: paths.configFile, options: [.atomic])
        } catch {
            throw ConfigError.writeFailed(error.localizedDescription)
        }
    }

    private func readData(_ url: URL) throws -> Data {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= Self.maxFileBytes else { throw ConfigError.unreadable("file is too large") }
        do { return try Data(contentsOf: url) } catch { throw ConfigError.unreadable(error.localizedDescription) }
    }

    private func quarantinePrimary() {
        let stamp = Int(Date().timeIntervalSince1970)
        let dest = paths.configDirectory.appendingPathComponent("config.corrupt-\(stamp).json")
        try? fm.moveItem(at: paths.configFile, to: dest)
    }
}

func ms(since start: Date) -> Int { Int((Date().timeIntervalSince(start) * 1000).rounded()) }
