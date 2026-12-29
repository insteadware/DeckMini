import Foundation
#if canImport(SQLite3)
import SQLite3
#endif

/// Mozilla-based browsers whose profiles DeckMini can target.
///
/// Safety rules (see docs/PLAN.md F3):
/// - The only arguments ever passed are `--profile <folder>` plus either `-new-tab <validated URL>` or
///   `--profiles-activate`.
/// - `<folder>` is always `<browser data folder>/Profiles/<one folder name>`. The browser creates a
///   missing `--profile` folder, so callers must check the profile is still listed first
///   (`MozillaProfiles.profiles` only lists folders that exist).
public enum MozillaBrowsers {
    public struct Browser: Sendable, Equatable {
        public let bundleIdentifier: String
        public let name: String
        /// Folder under `~/Library/Application Support` holding `profiles.ini`.
        public let macDataFolder: String
    }

    public static let all: [Browser] = [
        Browser(bundleIdentifier: "net.waterfox.waterfox", name: "Waterfox", macDataFolder: "Waterfox"),
    ]

    public static func browser(bundleIdentifier: String?) -> Browser? {
        guard let bundleIdentifier else { return nil }
        return all.first { $0.bundleIdentifier == bundleIdentifier }
    }

    public static func dataFolder(for browser: Browser, home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support").appendingPathComponent(browser.macDataFolder)
    }

    /// `Profiles/<name>`: exactly one ordinary folder name below `Profiles`.
    public static func isValidProfileDirectory(_ dir: String) -> Bool {
        let prefix = "Profiles/"
        guard dir.hasPrefix(prefix), dir.utf8.count <= 255 else { return false }
        let name = dir.dropFirst(prefix.count)
        return !name.isEmpty && !name.hasPrefix(".")
            && !name.unicodeScalars.contains { $0 == "/" || $0.properties.generalCategory == .control }
    }

    /// Launch arguments for opening `url` (or just a window, if nil) in `profile`.
    public static func launchArguments(for browser: Browser, profile: String, url: URL?, home: URL) -> [String]? {
        guard isValidProfileDirectory(profile) else { return nil }
        var args = ["--profile", dataFolder(for: browser, home: home).appendingPathComponent(profile).path]
        if let url {
            guard case .success = URLPolicy.validate(url) else { return nil }
            args += ["-new-tab", url.absoluteString]
        } else {
            // If that profile is already open, bring its window forward instead of opening another.
            args.append("--profiles-activate")
        }
        return args
    }
}

/// Reads the profile list of a Mozilla-based browser. Nothing is ever written.
///
/// There are two lists: `profiles.ini` (the classic Profile Manager) and, for profiles made with
/// the newer in-browser menu, `Profile Groups/<StoreID>.sqlite`. Profiles made in the browser are
/// missing from `profiles.ini`, which only holds one entry per group, so both are read.
public enum MozillaProfiles {
    static let maxIniBytes = 256 * 1024
    static let maxDatabaseBytes = 64 * 1024 * 1024
    static let maxProfiles = 100

    /// The process that has a profile open, or nil. Each open profile is its own copy of the browser,
    /// which holds a lock on `.parentlock` in the profile folder; the system says who holds it.
    /// Only asks: nothing is locked or written.
    public static func processID(using profile: String, browser: MozillaBrowsers.Browser,
                                 home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Int32? {
        guard MozillaBrowsers.isValidProfileDirectory(profile) else { return nil }
        let file = MozillaBrowsers.dataFolder(for: browser, home: home).appendingPathComponent(profile).appendingPathComponent(".parentlock")
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var lock = flock()
        lock.l_type = Int16(F_WRLCK)
        lock.l_whence = Int16(SEEK_SET)
        guard fcntl(fd, F_GETLK, &lock) == 0, lock.l_type != Int16(F_UNLCK), lock.l_pid > 0 else { return nil }
        return lock.l_pid
    }

    struct IniEntry: Equatable { var name: String; var path: String; var storeID: String? }

    public static func profiles(for browser: MozillaBrowsers.Browser,
                                home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [BrowserProfile] {
        let folder = MozillaBrowsers.dataFolder(for: browser, home: home)
        guard let data = readFile(folder.appendingPathComponent("profiles.ini"), limit: maxIniBytes) else { return [] }
        let entries = parseIni(data)

        var result: [BrowserProfile] = []
        var seen = Set<String>()
        func add(_ path: String, _ name: String) {
            guard result.count < maxProfiles, MozillaBrowsers.isValidProfileDirectory(path), !seen.contains(path) else { return }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return }
            seen.insert(path)
            let clean = String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.properties.generalCategory != .control }).prefix(64))
            result.append(BrowserProfile(directory: path, name: clean.isEmpty ? String(path.dropFirst("Profiles/".count)) : clean))
        }
        for entry in entries {
            // The group's own list goes first: it has the names shown in the browser's menu.
            if let id = entry.storeID {
                for row in groupProfiles(folder.appendingPathComponent("Profile Groups/\(id).sqlite")) { add(row.path, row.name) }
            }
            add(entry.path, entry.name)
        }
        return result
    }

    /// `[Profile<N>]` sections with a relative path, in file order.
    static func parseIni(_ data: Data) -> [IniEntry] {
        guard data.count <= maxIniBytes else { return [] }
        var entries: [IniEntry] = []
        var values: [String: String]?
        func finish() {
            // Absolute paths (IsRelative=0) point outside the browser's folder and are not offered.
            guard let v = values, v["IsRelative"] == "1", let path = v["Path"] else { return }
            entries.append(IniEntry(name: v["Name"] ?? "", path: path, storeID: v["StoreID"].flatMap { isValidStoreID($0) ? $0 : nil }))
        }
        for raw in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                finish()
                let digits = line.dropFirst("[Profile".count).dropLast()
                let isProfile = line.hasPrefix("[Profile") && line.hasSuffix("]") && !digits.isEmpty
                    && digits.utf8.allSatisfy { (0x30...0x39).contains($0) }
                values = isProfile ? [:] : nil
            } else if values != nil, let eq = line.firstIndex(of: "=") {
                values?[String(line[..<eq])] = String(line[line.index(after: eq)...])
            }
        }
        finish()
        return entries
    }

    /// Becomes part of a file name, so only plain characters are accepted.
    static func isValidStoreID(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
        }
    }

    private static func readFile(_ url: URL, limit: Int) -> Data? {
        guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              v.isRegularFile == true, let size = v.fileSize, size <= limit else { return nil }
        return try? Data(contentsOf: url)
    }

    private static func groupProfiles(_ file: URL) -> [(path: String, name: String)] {
        #if canImport(SQLite3)
        guard let v = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              v.isRegularFile == true, let size = v.fileSize, size <= maxDatabaseBytes else { return [] }
        // The database uses write-ahead logging. While the browser runs, recent changes are in the
        // `-wal` file, so read through it. After a clean quit that file is gone; `immutable` then
        // reads the database without SQLite creating helper files in the browser's folder.
        if FileManager.default.fileExists(atPath: file.path + "-wal"),
           let rows = query(file, options: "mode=ro&readonly_shm=1") { return rows }
        return query(file, options: "mode=ro&immutable=1") ?? []
        #else
        return []
        #endif
    }

    #if canImport(SQLite3)
    /// nil = the database could not be read with these options.
    private static func query(_ file: URL, options: String) -> [(path: String, name: String)]? {
        // Percent-encode everything SQLite's URI parser treats specially (`?`, `#`, `%`).
        guard let path = file.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2("file:\(path)?\(options)", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK
        else { return nil }
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 1024 * 1024)
        sqlite3_busy_timeout(db, 50) // runs on the main thread; never wait long for the browser
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT path, name FROM Profiles ORDER BY id LIMIT \(maxProfiles)", -1, &statement, nil) == SQLITE_OK
        else { return nil }
        var rows: [(path: String, name: String)] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let p = sqlite3_column_text(statement, 0), let n = sqlite3_column_text(statement, 1) else { continue }
                rows.append((String(cString: p), String(cString: n)))
            case SQLITE_DONE: return rows
            default: return nil
            }
        }
    }
    #endif
}
