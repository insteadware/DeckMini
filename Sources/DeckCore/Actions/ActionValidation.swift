import Foundation

/// Validation errors for actions. `code` values are stable and appear in logs.
public enum ActionValidationError: Error, Equatable, Sendable, CustomStringConvertible {
    case urlEmpty
    case urlTooLong
    case urlUnsupportedScheme(String)
    case urlMissingHost
    case urlContainsCredentials
    case appMissingIdentifier
    case appPathNotAbsolute
    case appPathNotAppBundle
    case appPathTraversal
    case appBundleIdentifierInvalid
    case profileNotSupported
    case profileInvalid
    case folderMissing(UUID)
    case extraNotAllowed
    case needsOpener
    case styleTitleTooLong
    case styleTitleInvalid
    case styleSymbolInvalid
    case styleImageIDInvalid

    public var code: String {
        switch self {
        case .urlEmpty: return "E_URL_EMPTY"
        case .urlTooLong: return "E_URL_TOO_LONG"
        case .urlUnsupportedScheme: return "E_URL_SCHEME"
        case .urlMissingHost: return "E_URL_HOST"
        case .urlContainsCredentials: return "E_URL_CREDENTIALS"
        case .appMissingIdentifier: return "E_APP_MISSING"
        case .appPathNotAbsolute: return "E_APP_PATH_RELATIVE"
        case .appPathNotAppBundle: return "E_APP_NOT_BUNDLE"
        case .appPathTraversal: return "E_APP_PATH_TRAVERSAL"
        case .appBundleIdentifierInvalid: return "E_APP_BUNDLE_ID"
        case .profileNotSupported: return "E_PROFILE_BROWSER"
        case .profileInvalid: return "E_PROFILE_INVALID"
        case .folderMissing: return "E_FOLDER_MISSING"
        case .extraNotAllowed: return "E_EXTRA_ACTION"
        case .needsOpener: return "E_NO_OPENER"
        case .styleTitleTooLong: return "E_STYLE_TITLE_LONG"
        case .styleTitleInvalid: return "E_STYLE_TITLE"
        case .styleSymbolInvalid: return "E_STYLE_SYMBOL"
        case .styleImageIDInvalid: return "E_STYLE_IMAGE_ID"
        }
    }

    public var description: String {
        switch self {
        case .urlEmpty: return "Enter a web address."
        case .urlTooLong: return "The web address is too long."
        case .urlUnsupportedScheme(let s): return "“\(s):” links are not allowed. Use http, https or mailto."
        case .urlMissingHost: return "The web address needs a host name."
        case .urlContainsCredentials: return "Web addresses with an embedded user name or password are not allowed."
        case .appMissingIdentifier: return "Choose an application."
        case .appPathNotAbsolute: return "Application path must be absolute."
        case .appPathNotAppBundle: return "Only application bundles (.app) can be opened."
        case .appPathTraversal: return "Application path must not contain “..”."
        case .appBundleIdentifierInvalid: return "Invalid bundle identifier."
        case .profileNotSupported: return "Profiles are only supported for Chrome, Brave, Edge, Chromium and Waterfox."
        case .profileInvalid: return "Invalid browser profile."
        case .folderMissing: return "The linked folder no longer exists."
        case .extraNotAllowed: return "Folders can only be opened with a tap."
        case .needsOpener: return "Minimize / Show and Quit work only if this key also opens an app or link, on another kind of press."
        case .styleTitleTooLong: return "Labels can be at most \(StylePolicy.maxTitleLength) characters."
        case .styleTitleInvalid: return "Labels cannot contain control characters."
        case .styleSymbolInvalid: return "Unknown symbol name."
        case .styleImageIDInvalid: return "Invalid image reference."
        }
    }
}

public enum URLPolicy {
    /// Schemes allowed for Open URL. Everything else — including file:, javascript:, data:,
    /// custom app schemes and x-callback URLs — is rejected (simplest secure default).
    public static let allowedSchemes: Set<String> = ["http", "https", "mailto"]
    public static let maxLength = 2048

    /// Parses user input; adds `https://` if the user typed a bare host like `example.com`.
    public static func parse(_ input: String) -> Result<URL, ActionValidationError> {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.urlEmpty) }
        var candidate = trimmed
        if !candidate.contains(":") { candidate = "https://" + candidate }
        guard let url = URL(string: candidate) else { return .failure(.urlUnsupportedScheme("invalid")) }
        return validate(url).map { url }
    }

    public static func validate(_ url: URL) -> Result<Void, ActionValidationError> {
        let raw = url.absoluteString
        guard !raw.isEmpty else { return .failure(.urlEmpty) }
        guard raw.count <= maxLength else { return .failure(.urlTooLong) }
        guard let scheme = url.scheme?.lowercased() else { return .failure(.urlUnsupportedScheme("none")) }
        guard allowedSchemes.contains(scheme) else { return .failure(.urlUnsupportedScheme(scheme)) }
        if scheme == "http" || scheme == "https" {
            guard let host = url.host, !host.isEmpty else { return .failure(.urlMissingHost) }
            if url.user != nil || url.password != nil { return .failure(.urlContainsCredentials) }
        }
        return .success(())
    }
}

public enum ApplicationPolicy {
    /// An app reference plus an optional browser profile.
    public static func validate(bundleIdentifier: String?, path: String?, profile: String?) -> Result<Void, ActionValidationError> {
        if case .failure(let e) = validate(bundleIdentifier: bundleIdentifier, path: path) { return .failure(e) }
        guard let profile else { return .success(()) }
        guard ProfiledBrowsers.isSupported(bundleIdentifier) else { return .failure(.profileNotSupported) }
        guard ProfiledBrowsers.isValidProfile(profile, bundleIdentifier: bundleIdentifier) else { return .failure(.profileInvalid) }
        return .success(())
    }

    public static func validate(_ app: AppRef) -> Result<Void, ActionValidationError> {
        validate(bundleIdentifier: app.bundleIdentifier, path: app.path, profile: app.profileDirectory)
    }

    public static func validate(bundleIdentifier: String?, path: String?) -> Result<Void, ActionValidationError> {
        let bid = bundleIdentifier
        let p = path
        if (bid ?? "").isEmpty && (p ?? "").isEmpty { return .failure(.appMissingIdentifier) }
        if let bid, !bid.isEmpty {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
            if bid.unicodeScalars.contains(where: { !allowed.contains($0) }) || bid.count > 255 {
                return .failure(.appBundleIdentifierInvalid)
            }
        }
        if let p, !p.isEmpty {
            guard p.hasPrefix("/"), p.utf8.count <= ConfigValidator.maxTextBytes else { return .failure(.appPathNotAbsolute) }
            let components = p.split(separator: "/")
            if components.contains("..") { return .failure(.appPathTraversal) }
            var trimmedPath = p
            while trimmedPath.hasSuffix("/") && trimmedPath.count > 1 { trimmedPath.removeLast() }
            guard trimmedPath.lowercased().hasSuffix(".app") else { return .failure(.appPathNotAppBundle) }
        }
        return .success(())
    }
}

public enum ActionValidator {
    /// Double-tap and hold actions follow the same rules, but can't be folders (each folder has
    /// exactly one key).
    public static func validateExtra(_ action: Action) -> Result<Void, ActionValidationError> {
        switch action {
        case .openFolder, .empty: return .failure(.extraNotAllowed)
        case .openURL, .openApplication, .toggleMicrophoneMute, .minimize, .quit: return validate(action, in: nil)
        }
    }

    /// `minimize` and `quit` act on what the same key opens, so the key must open something.
    public static func validateAppControl(_ slot: Slot) -> Result<Void, ActionValidationError> {
        slot.actions.contains(where: \.controlsApp) && slot.opener == nil ? .failure(.needsOpener) : .success(())
    }

    public static func validate(_ action: Action, in config: DeckConfig?) -> Result<Void, ActionValidationError> {
        switch action {
        case .openURL(let url, let browser):
            if let browser, case .failure(let e) = ApplicationPolicy.validate(browser) {
                return .failure(e)
            }
            return URLPolicy.validate(url)
        case .openApplication(let bid, let path, let profile):
            return ApplicationPolicy.validate(bundleIdentifier: bid, path: path, profile: profile)
        case .openFolder(let id):
            if let config, config.folder(id) == nil { return .failure(.folderMissing(id)) }
            return .success(())
        case .toggleMicrophoneMute, .minimize, .quit, .empty:
            return .success(())
        }
    }
}

public enum StylePolicy {
    public static let maxTitleLength = 24

    public static func validate(_ style: KeyStyle) -> Result<Void, ActionValidationError> {
        if let t = style.title {
            if t.count > maxTitleLength || t.utf8.count > ConfigValidator.maxTextBytes { return .failure(.styleTitleTooLong) }
            // Not `CharacterSet.controlCharacters`: that also holds the joiner used in emoji like 👨‍👩‍👧.
            if t.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
                return .failure(.styleTitleInvalid)
            }
        }
        if case .failure(let e) = validateIcon(style.icon) { return .failure(e) }
        return validateIcon(style.pressedIcon)
    }

    private static func validateIcon(_ icon: KeyIcon?) -> Result<Void, ActionValidationError> {
        switch icon {
        case .symbol(let name)?:
            let ok = !name.isEmpty && name.count <= 64 &&
                name.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "." }
            if !ok { return .failure(.styleSymbolInvalid) }
        case .appIcon(let app)?:
            return ApplicationPolicy.validate(bundleIdentifier: app.bundleIdentifier, path: app.path)
        case .image(let id)?:
            if !IconStore.isValidID(id) { return .failure(.styleImageIDInvalid) }
        case .none?, nil:
            break
        }
        return .success(())
    }
}
