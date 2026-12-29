import Foundation

/// Chromium-based browsers whose profiles DeckMini can target, and how to read their profile list.
///
/// Safety rules (see docs/PLAN.md F2):
/// - The only launch argument DeckMini ever passes to these browsers is `--profile-directory=<dir>`
///   (plus the already-validated URL being opened, or the fixed page of `ChromiumHelper`).
/// - Only browsers on this fixed allowlist, identified by bundle ID.
/// - `<dir>` must look like a Chromium profile folder name and exist in the browser's own
///   `Local State` file at launch time.
public enum ChromiumBrowsers {
    public struct Browser: Sendable, Equatable {
        public let bundleIdentifier: String
        public let name: String
        /// Folder under `~/Library/Application Support` holding `Local State`.
        public let macDataFolder: String
    }

    public static let all: [Browser] = [
        Browser(bundleIdentifier: "com.google.Chrome", name: "Google Chrome", macDataFolder: "Google/Chrome"),
        Browser(bundleIdentifier: "com.google.Chrome.beta", name: "Google Chrome Beta", macDataFolder: "Google/Chrome Beta"),
        Browser(bundleIdentifier: "com.google.Chrome.canary", name: "Google Chrome Canary", macDataFolder: "Google/Chrome Canary"),
        Browser(bundleIdentifier: "com.brave.Browser", name: "Brave", macDataFolder: "BraveSoftware/Brave-Browser"),
        Browser(bundleIdentifier: "com.microsoft.edgemac", name: "Microsoft Edge", macDataFolder: "Microsoft Edge"),
        Browser(bundleIdentifier: "org.chromium.Chromium", name: "Chromium", macDataFolder: "Chromium"),
    ]

    public static func browser(bundleIdentifier: String?) -> Browser? {
        guard let bundleIdentifier else { return nil }
        return all.first { $0.bundleIdentifier == bundleIdentifier }
    }

    /// `Default`, `Profile 1` … `Profile 999`, or `Guest Profile`.
    public static func isValidProfileDirectory(_ dir: String) -> Bool {
        if dir == "Default" || dir == "Guest Profile" { return true }
        guard dir.hasPrefix("Profile ") else { return false }
        let n = dir.utf8.dropFirst("Profile ".utf8.count)
        return (1...3).contains(n.count) && n.allSatisfy { (0x30...0x39).contains($0) } && n.first != 0x30
    }

    /// Launch arguments for opening `url` (or just a window, if nil) in `profile`.
    /// URLs must already have passed `URLPolicy` (http/https/mailto), so they can never be
    /// mistaken for a command-line switch.
    public static func launchArguments(profile: String, url: URL?) -> [String]? {
        guard isValidProfileDirectory(profile) else { return nil }
        var args = ["--profile-directory=\(profile)"]
        if let url {
            guard case .success = URLPolicy.validate(url) else { return nil }
            args.append(url.absoluteString)
        }
        return args
    }
}

public enum ChromiumLocalState {
    /// Largest `Local State` file DeckMini will read.
    public static let maxBytes = 8 * 1024 * 1024

    public static func url(for browser: ChromiumBrowsers.Browser,
                           home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Library/Application Support")
            .appendingPathComponent(browser.macDataFolder)
            .appendingPathComponent("Local State")
    }

    /// Profiles in the browser's own menu order. Only folder names and display names are kept
    /// (no account names or e-mail addresses).
    public static func parse(_ data: Data) -> [BrowserProfile] {
        guard data.count <= maxBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = root["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: Any] else { return [] }
        var profiles: [BrowserProfile] = cache.compactMap { dir, value in
            guard ChromiumBrowsers.isValidProfileDirectory(dir), dir != "Guest Profile" else { return nil }
            let info = value as? [String: Any]
            let name = (info?["name"] as? String).map { String($0.prefix(64)) } ?? dir
            return BrowserProfile(directory: dir, name: name.isEmpty ? dir : name)
        }
        let listed = (profile["profiles_order"] as? [String] ?? []).prefix(1000)
        let order = Dictionary(listed.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        profiles.sort { a, b in
            let ia = order[a.directory] ?? Int.max
            let ib = order[b.directory] ?? Int.max
            if ia != ib { return ia < ib }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        return profiles
    }

    public static func profiles(for browser: ChromiumBrowsers.Browser,
                                home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [BrowserProfile] {
        let file = url(for: browser, home: home)
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxBytes,
              let data = try? Data(contentsOf: file) else { return [] }
        return parse(data)
    }
}
