import Foundation

/// DeckMini Helper: an optional extension the user adds to a Chromium browser profile
/// (`Resources/ChromeHelper`). These browsers run all profiles as one app, so macOS can't hide just
/// one; the extension can minimize or close its own profile's windows. DeckMini starts it by opening its page
/// in that profile with the normal launch arguments. Nothing is sent back.
public enum ChromiumHelper {
    /// Fixed by the `key` in the extension's manifest.
    public static let extensionID = "kgpokjonpodgfhngbciimnobjlobllod"
    public static let files = ["manifest.json", "background.js", "deckmini.html", "deckmini.js"]

    public enum Command: Equatable, Sendable {
        case toggle
        /// Bring the windows back if DeckMini minimized them.
        case show
        /// Close the profile's windows.
        case close
    }

    public static func arguments(_ command: Command, profile: String) -> [String]? {
        guard ChromiumBrowsers.isValidProfileDirectory(profile) else { return nil }
        let fragment: String
        switch command {
        case .toggle: fragment = "toggle"
        case .show: fragment = "show"
        case .close: fragment = "close"
        }
        return ["--profile-directory=\(profile)", "chrome-extension://\(extensionID)/deckmini.html#\(fragment)"]
    }

    /// Whether the extension was added to a profile. Only checks that its storage folder exists.
    public static func isInstalled(profile: String, bundleIdentifier: String?,
                                   home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        guard let browser = ChromiumBrowsers.browser(bundleIdentifier: bundleIdentifier),
              ChromiumBrowsers.isValidProfileDirectory(profile) else { return false }
        let folder = ChromiumLocalState.url(for: browser, home: home).deletingLastPathComponent()
            .appendingPathComponent(profile).appendingPathComponent("Local Extension Settings").appendingPathComponent(extensionID)
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
