import Foundation

/// One profile of a supported browser.
public struct BrowserProfile: Equatable, Hashable, Sendable, Identifiable {
    /// Identifies the profile in its browser and in DeckMini's config: a Chromium profile folder
    /// (`Profile 1`) or a Waterfox folder relative to its data folder (`Profiles/ab12cd34.Work`).
    public var directory: String
    public var name: String
    public var id: String { directory }

    public init(directory: String, name: String) {
        self.directory = directory
        self.name = name
    }
}

/// Every browser whose profiles DeckMini can target, whichever engine it uses.
/// Browsers are recognised by bundle ID only; anything not on the fixed lists has no profiles.
/// (Safari has no launch option for profiles; see docs/PLAN.md F3.)
public enum ProfiledBrowsers {
    public static var bundleIdentifiers: [String] {
        ChromiumBrowsers.all.map(\.bundleIdentifier) + MozillaBrowsers.all.map(\.bundleIdentifier)
    }

    public static func isSupported(_ bundleIdentifier: String?) -> Bool {
        ChromiumBrowsers.browser(bundleIdentifier: bundleIdentifier) != nil
            || MozillaBrowsers.browser(bundleIdentifier: bundleIdentifier) != nil
    }

    /// Whether `profile` has the right shape for this browser (not whether it exists).
    public static func isValidProfile(_ profile: String, bundleIdentifier: String?) -> Bool {
        if ChromiumBrowsers.browser(bundleIdentifier: bundleIdentifier) != nil {
            return ChromiumBrowsers.isValidProfileDirectory(profile)
        }
        if MozillaBrowsers.browser(bundleIdentifier: bundleIdentifier) != nil {
            return MozillaBrowsers.isValidProfileDirectory(profile)
        }
        return false
    }

    /// Profiles read from the browser's own files (read-only).
    public static func profiles(bundleIdentifier: String?,
                                home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [BrowserProfile] {
        if let b = ChromiumBrowsers.browser(bundleIdentifier: bundleIdentifier) {
            return ChromiumLocalState.profiles(for: b, home: home)
        }
        if let b = MozillaBrowsers.browser(bundleIdentifier: bundleIdentifier) {
            return MozillaProfiles.profiles(for: b, home: home)
        }
        return []
    }

    /// How a browser runs a profile.
    public enum ProfileProcess: Equatable, Sendable {
        /// One process for all profiles (Chrome and relatives): macOS can't hide or quit just one.
        case shared
        /// A process of its own; nil if the profile isn't open.
        case own(Int32?)
    }

    public static func process(for profile: String, bundleIdentifier: String?,
                               home: URL = FileManager.default.homeDirectoryForCurrentUser) -> ProfileProcess {
        guard let b = MozillaBrowsers.browser(bundleIdentifier: bundleIdentifier) else { return .shared }
        return .own(MozillaProfiles.processID(using: profile, browser: b, home: home))
    }

    /// Fixed-shape launch arguments, or nil if the profile or URL is not acceptable.
    public static func launchArguments(bundleIdentifier: String?, profile: String, url: URL?,
                                       home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String]? {
        if ChromiumBrowsers.browser(bundleIdentifier: bundleIdentifier) != nil {
            return ChromiumBrowsers.launchArguments(profile: profile, url: url)
        }
        if let b = MozillaBrowsers.browser(bundleIdentifier: bundleIdentifier) {
            return MozillaBrowsers.launchArguments(for: b, profile: profile, url: url, home: home)
        }
        return nil
    }
}
