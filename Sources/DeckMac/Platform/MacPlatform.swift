import AppKit
import ImageIO
import UniformTypeIdentifiers
import DeckCore

/// Hands URLs and applications to macOS (LaunchServices). DeckMini itself never fetches anything:
/// the default browser/mail app performs any network access.
@MainActor
enum MacActionPerformer {
    enum Failure: Error {
        case invalid(String)
        case appNotFound
        case appNotRunning
        case appCannotQuit
        case launchServices(String)

        var code: String {
            switch self {
            case .invalid(let c): return c
            case .appNotFound: return "E_APP_NOT_FOUND"
            case .appNotRunning: return "E_APP_NOT_RUNNING"
            case .appCannotQuit: return "E_APP_CANNOT_QUIT"
            case .launchServices: return "E_OPEN_FAILED"
            }
        }
    }

    /// Open a link with the default handler, or with a specific browser app if one is chosen.
    /// Result of a launch that worked, possibly with a fallback worth logging.
    struct LaunchNote {
        var warningCode: String?
        /// The browser was hidden and was only brought back; the link was not opened again.
        var restored = false
    }

    static func openURL(_ url: URL, browser: AppRef?) async throws -> LaunchNote {
        if case .failure(let e) = URLPolicy.validate(url) { throw Failure.invalid(e.code) }
        if let browser, case .failure(let e) = ApplicationPolicy.validate(browser) { throw Failure.invalid(e.code) }
        if try await restoreWithHelper(.openURL(url, browser: browser)) { return LaunchNote(restored: true) }
        if try await restoreHiddenBrowser(for: .openURL(url, browser: browser)) { return LaunchNote(restored: true) }
        guard let browser else {
            guard NSWorkspace.shared.open(url) else { throw Failure.launchServices("NSWorkspace.open returned false") }
            return LaunchNote()
        }
        let app = try resolveApp(bundleIdentifier: browser.bundleIdentifier, path: browser.path)
        if let profile = browser.profileDirectory {
            if BrowserProfiles.exists(profile, bundleIdentifier: browser.bundleIdentifier) {
                try await launchBrowser(app, bundleIdentifier: browser.bundleIdentifier, profile: profile, url: url)
                return LaunchNote()
            }
            // Profile was deleted in the browser: open normally there, and say so in the log.
            try await open(url, with: app)
            return LaunchNote(warningCode: "E_PROFILE_MISSING")
        }
        try await open(url, with: app)
        return LaunchNote()
    }

    static func openApplication(bundleIdentifier: String?, path: String?, profile: String?) async throws -> LaunchNote {
        if case .failure(let e) = ApplicationPolicy.validate(bundleIdentifier: bundleIdentifier, path: path, profile: profile) {
            throw Failure.invalid(e.code)
        }
        let app = try resolveApp(bundleIdentifier: bundleIdentifier, path: path)
        if try await restoreWithHelper(.openApplication(bundleIdentifier: bundleIdentifier, path: path, profile: profile)) {
            return LaunchNote(restored: true)
        }
        if let profile {
            if BrowserProfiles.exists(profile, bundleIdentifier: bundleIdentifier) {
                try await launchBrowser(app, bundleIdentifier: bundleIdentifier, profile: profile, url: nil)
                return LaunchNote()
            }
            try await launch(app, configuration: NSWorkspace.OpenConfiguration())
            return LaunchNote(warningCode: "E_PROFILE_MISSING")
        }
        try await launch(app, configuration: NSWorkspace.OpenConfiguration())
        return LaunchNote()
    }

    /// Hide the app that `opener` opens, or show it again if it is already hidden. For a link that is
    /// the browser (or mail app). This is what ⌘H does and needs no permission; minimizing single
    /// windows into the Dock would need Accessibility.
    static func toggleHidden(_ opener: Action?) async throws {
        guard let opener, opener.opensApp else { throw Failure.invalid(ActionValidationError.needsOpener.code) }
        let target = try target(of: opener)
        let running = target.running
        guard !running.isEmpty else { throw Failure.appNotRunning }
        if target.usesHelper, let profile = target.sharedProfile, !running.allSatisfy(\.isHidden) {
            try await runHelper(.toggle, target: target, profile: profile)
            minimizedByHelper.insert(target.key)
            links.hid(opener, in: target.key)
            return
        }
        if running.allSatisfy(\.isHidden) {
            try await show(target)
        } else {
            for r in running where !r.isHidden { r.hide() }
            links.hid(opener, in: target.key)
        }
    }

    /// Ask the app that `opener` opens to quit, like ⌘Q: it can still ask about unsaved work. Never
    /// forced. Needs no permission. For one profile of a browser that runs them all as one app, the
    /// helper extension closes that profile's windows instead, if it was added there.
    static func quit(_ opener: Action?) async throws {
        guard let opener, opener.opensApp else { throw Failure.invalid(ActionValidationError.needsOpener.code) }
        let target = try target(of: opener)
        let running = target.running
        guard !running.isEmpty else { throw Failure.appNotRunning }
        if target.usesHelper, let profile = target.sharedProfile {
            minimizedByHelper.remove(target.key)
            try await runHelper(.close, target: target, profile: profile)
            return
        }
        // Finder has no ⌘Q; without it the desktop and Finder windows are gone.
        guard !running.contains(where: { $0.bundleIdentifier == "com.apple.finder" }) else { throw Failure.appCannotQuit }
        let asked = running.map { $0.terminate() }
        guard asked.contains(true) else { throw Failure.appCannotQuit }
    }

    private static var links = LinkMemory()

    /// Browser profiles whose windows DeckMini last asked the helper extension to minimize or show.
    private static var minimizedByHelper = Set<String>()

    /// For a tap: bring back windows the helper minimized. Returns false if the key should open
    /// what it opens as usual.
    private static func restoreWithHelper(_ opener: Action) async throws -> Bool {
        guard let target = try? target(of: opener), target.usesHelper, let profile = target.sharedProfile,
              minimizedByHelper.remove(target.key) != nil, !target.running.isEmpty else { return false }
        if case .openURL = opener {
            // Another link's page has to open, not just the windows.
            guard links.shouldOnlyShow(opener, in: target.key) else { return false }
            links.used(opener, in: target.key)
        }
        try await runHelper(.show, target: target, profile: profile)
        return true
    }

    /// Opens the helper extension's page in one profile of a running browser.
    private static func runHelper(_ command: ChromiumHelper.Command, target: Target, profile: String) async throws {
        guard let args = ChromiumHelper.arguments(command, profile: profile) else { throw Failure.invalid("E_PROFILE_INVALID") }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.arguments = args
        cfg.createsNewApplicationInstance = true
        try await launch(target.app, configuration: cfg, activates: command != .toggle && command != .close)
    }

    /// If the link's browser is hidden and this was the last link used in it, show it as it was left.
    /// Returns false if the link should be opened normally.
    private static func restoreHiddenBrowser(for link: Action) async throws -> Bool {
        guard let target = try? target(of: link) else { return false } // opening reports the real error
        let running = target.running
        let restore = !running.isEmpty && running.allSatisfy(\.isHidden) && links.shouldOnlyShow(link, in: target.key)
        links.used(link, in: target.key)
        if restore { try await show(target) }
        return restore
    }

    /// What Minimize / Show and Quit act on: an app, or one profile of a browser that runs each
    /// profile as its own copy (Waterfox).
    private struct Target {
        var app: URL
        var bundleIdentifier: String?
        /// Set only if the profile has its own process.
        var profile: String?
        /// A profile that shares the browser's process with the others (Chrome and relatives).
        var sharedProfile: String?

        var usesHelper: Bool {
            sharedProfile.map { ChromiumHelper.isInstalled(profile: $0, bundleIdentifier: bundleIdentifier) } ?? false
        }

        /// For `LinkMemory`.
        var key: String { (bundleIdentifier ?? app.path) + ((profile ?? (usesHelper ? sharedProfile : nil)).map { "|" + $0 } ?? "") }

        @MainActor var running: [NSRunningApplication] {
            let copies = NSWorkspace.shared.runningApplications.filter {
                bundleIdentifier != nil ? $0.bundleIdentifier == bundleIdentifier : $0.bundleURL == app
            }
            guard let profile, case .own(let pid) = ProfiledBrowsers.process(for: profile, bundleIdentifier: bundleIdentifier) else { return copies }
            return copies.filter { $0.processIdentifier == pid }
        }
    }

    /// The app an action opens: the chosen one, or the default app for a link.
    private static func target(of opener: Action) throws -> Target {
        let app: URL, profile: String?
        switch opener {
        case .openURL(let url, nil):
            guard let handler = NSWorkspace.shared.urlForApplication(toOpen: url) else { throw Failure.appNotFound }
            (app, profile) = (handler, nil)
        case .openURL(_, let browser?):
            app = try resolveApp(bundleIdentifier: browser.bundleIdentifier, path: browser.path)
            profile = browser.profileDirectory
        case .openApplication(let bid, let path, let dir):
            app = try resolveApp(bundleIdentifier: bid, path: path)
            profile = dir
        case .toggleMicrophoneMute, .openFolder, .minimize, .quit, .empty:
            throw Failure.invalid(ActionValidationError.needsOpener.code)
        }
        let bid = Bundle(url: app)?.bundleIdentifier
        var target = Target(app: app, bundleIdentifier: bid)
        // A deleted profile's key opens the browser normally, so it acts on the browser as a whole.
        if let profile, BrowserProfiles.exists(profile, bundleIdentifier: bid) {
            if ProfiledBrowsers.process(for: profile, bundleIdentifier: bid) == .shared {
                target.sharedProfile = profile
            } else {
                target.profile = profile
            }
        }
        return target
    }

    private static func show(_ target: Target) async throws {
        let running = target.running
        for r in running { r.unhide() }
        if let profile = target.profile {
            // Several copies can be running; this asks the one with the profile to come forward.
            try await launchBrowser(target.app, bundleIdentifier: target.bundleIdentifier, profile: profile, url: nil)
        } else {
            // Opening a running app brings it to the front.
            try await launch(running.first?.bundleURL ?? target.app, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// Resolve to an on-disk application bundle (never a bare executable).
    private static func resolveApp(bundleIdentifier: String?, path: String?) throws -> URL {
        guard let resolved = AppResolver.resolve(bundleIdentifier: bundleIdentifier, path: path, fresh: true) else { throw Failure.appNotFound }
        guard (try? resolved.url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .application) == true else {
            throw Failure.invalid("E_APP_NOT_BUNDLE")
        }
        return resolved.url
    }

    private static func open(_ url: URL, with app: URL) async throws {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        do { _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: cfg) }
        catch { throw Failure.launchServices(error.localizedDescription) }
    }

    private static func launch(_ app: URL, configuration cfg: NSWorkspace.OpenConfiguration, activates: Bool = true) async throws {
        cfg.activates = activates
        do { _ = try await NSWorkspace.shared.openApplication(at: app, configuration: cfg) }
        catch { throw Failure.launchServices(error.localizedDescription) }
    }

    /// Open a browser in a profile. Arguments come only from `ProfiledBrowsers.launchArguments`
    /// (a fixed profile option + validated URL).
    /// `createsNewApplicationInstance` lets an already-running browser receive the request: the
    /// short-lived new instance hands it to the running one and exits (same as `open -na … --args`).
    private static func launchBrowser(_ app: URL, bundleIdentifier: String?, profile: String, url: URL?) async throws {
        // The app could have been found by its saved path; only pass options to the browser itself.
        guard Bundle(url: app)?.bundleIdentifier == bundleIdentifier else { throw Failure.appNotFound }
        guard let args = ProfiledBrowsers.launchArguments(bundleIdentifier: bundleIdentifier, profile: profile, url: url) else { throw Failure.invalid("E_PROFILE_INVALID") }
        // The new page or window request goes to the copy that has the profile open; show it first.
        if case .own(let pid?) = ProfiledBrowsers.process(for: profile, bundleIdentifier: bundleIdentifier),
           let copy = NSRunningApplication(processIdentifier: pid), copy.bundleIdentifier == bundleIdentifier { copy.unhide() }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.arguments = args
        cfg.createsNewApplicationInstance = true
        try await launch(app, configuration: cfg)
    }

    /// Installed apps that can open web links (Safari, Chrome, Firefox, …), by display name, plus the
    /// key's own browser if it is somewhere macOS doesn't list.
    static func installedBrowsers(current: AppRef?) -> [(name: String, ref: AppRef)] {
        guard let probe = URL(string: "https://example.com") else { return [] }
        var seen = Set<String>()
        let own = current.flatMap { AppResolver.resolve(bundleIdentifier: $0.bundleIdentifier, path: $0.path)?.url }
        return (NSWorkspace.shared.urlsForApplications(toOpen: probe) + [own].compactMap { $0 }).compactMap { url in
            guard url.pathExtension == "app" else { return nil }
            let bid = Bundle(url: url)?.bundleIdentifier
            guard seen.insert(bid ?? url.path).inserted else { return nil }
            return (AppResolver.displayName(url), AppRef(bundleIdentifier: bid, path: url.path))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Application picker restricted to .app bundles.
    static func chooseApplication(title: String = "Choose an Application") -> (bundleIdentifier: String?, path: String)? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (Bundle(url: url)?.bundleIdentifier, url.path)
    }
}

/// Puts the helper extension where the user can add it to a browser profile.
@MainActor
enum ChromiumHelperSetup {
    enum Failure: Error { case missing }

    /// Where the disk image tells people to put it.
    static let applicationsFolder = URL(fileURLWithPath: "/Applications/DeckMini Chrome Extension", isDirectory: true)

    private static func ownFolder(_ configDirectory: URL) -> URL { configDirectory.appendingPathComponent("Chrome Helper", isDirectory: true) }

    /// Keeps copies the user already set up current. The browser reads the files again on each use.
    static func updateIfInstalled(in configDirectory: URL, applications: URL = applicationsFolder, source: URL? = bundled) {
        guard let source else { return }
        for folder in [ownFolder(configDirectory), applications] where isOurs(folder, source: source) { try? copy(source, to: folder) }
    }

    /// The folder to add to the browser: the one in Applications if it is there, else a copy made
    /// here (browsers can't pick a folder inside an app). Safe to repeat; also updates an older copy.
    static func install(into configDirectory: URL, applications: URL = applicationsFolder, source: URL? = bundled) throws -> URL {
        guard let source else { throw Failure.missing }
        if isOurs(applications, source: source) {
            try? copy(source, to: applications)
            return applications
        }
        let folder = ownFolder(configDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try copy(source, to: folder)
        return folder
    }

    static var bundled: URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("ChromeHelper", isDirectory: true),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// A real folder holding this extension (same key), so nothing else is ever overwritten.
    private static func isOurs(_ folder: URL, source: URL) -> Bool {
        func key(_ f: URL) -> String? {
            guard let d = try? Data(contentsOf: f.appendingPathComponent("manifest.json")), d.count < 64 * 1024 else { return nil }
            return (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["key"] as? String
        }
        // Looks at the item itself; a folder URL's resource values would follow a link.
        guard (try? FileManager.default.attributesOfItem(atPath: folder.path)[.type]) as? FileAttributeType == .typeDirectory,
              let own = key(source) else { return false }
        return key(folder) == own
    }

    private static func copy(_ source: URL, to folder: URL) throws {
        for name in ChromiumHelper.files {
            let new = try Data(contentsOf: source.appendingPathComponent(name)), file = folder.appendingPathComponent(name)
            if (try? Data(contentsOf: file)) != new { try new.write(to: file, options: .atomic) }
        }
    }
}

/// Help → Collect Logs… / Reveal Logs in Finder.
@MainActor
enum LogCollector {
    static func collect(logger: DeckLogger, diagnostics: DiagnosticsInfo) {
        logger.log(.info, .diagnostics, "collect_logs_started")
        let panel = NSSavePanel()
        panel.title = "Collect Logs"
        panel.message = "Saves DeckMini's local logs and a diagnostics summary. Nothing is uploaded."
        panel.nameFieldStringValue = DiagnosticsInfo.bundleFileName()
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dest = panel.url else {
            logger.log(.info, .diagnostics, "collect_logs", ["result": "cancelled"])
            return
        }
        do {
            try DiagnosticsBundle.write(to: dest, logFiles: logger.logFiles(), diagnostics: diagnostics)
            logger.log(.info, .diagnostics, "collect_logs", ["result": "ok"])
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } catch {
            logger.log(.error, .diagnostics, "collect_logs", ["result": "failed", "error_code": "E_DIAG_WRITE"])
            let alert = NSAlert()
            alert.messageText = "Could not save logs"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    static func reveal(logger: DeckLogger) {
        logger.flush()
        try? FileManager.default.createDirectory(at: logger.directory, withIntermediateDirectories: true)
        let files = logger.logFiles()
        if files.isEmpty {
            NSWorkspace.shared.open(logger.directory)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(files)
        }
    }
}

/// Imports a user-chosen image as a key icon: decoded locally with ImageIO/AppKit, scaled to
/// fit 256×256, re-encoded as PNG and stored in DeckMini's own icons folder. The original file
/// is not referenced afterwards. Nothing is downloaded.
@MainActor
enum IconImporter {
    static let maxSourceBytes = 25 * 1024 * 1024
    static let side: CGFloat = 256
    /// Fits any real photo; stops a small file that declares an enormous picture.
    static let maxSourcePixels = 100_000_000

    enum Failure: Error, CustomStringConvertible {
        case tooLarge, tooManyPixels, unreadable, encodeFailed, store(String)
        var description: String {
            switch self {
            case .tooLarge: return "That image is larger than 25 MB."
            case .tooManyPixels: return "That image has too many pixels. Use one below 100 megapixels."
            case .unreadable: return "That file could not be read as an image."
            case .encodeFailed: return "The image could not be converted."
            case .store(let s): return "The image could not be saved (\(s))."
            }
        }
    }

    /// Shows an open panel; returns the stored image id, or nil if cancelled.
    static func chooseAndImport(into store: IconStore) throws -> String? {
        let panel = NSOpenPanel()
        panel.title = "Choose an Image for This Key"
        panel.message = "PNG, JPEG, HEIC, TIFF, PDF or SVG. DeckMini keeps its own copy."
        panel.allowedContentTypes = [.image, .pdf, .svg]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return try importImage(at: url, into: store)
    }

    static func importImage(at url: URL, into store: IconStore) throws -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxSourceBytes else { throw Failure.tooLarge }
        // Reads only the header. PDF and SVG have no pixel size and are drawn at key size.
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = info[kCGImagePropertyPixelWidth] as? Double, let h = info[kCGImagePropertyPixelHeight] as? Double,
           w * h > Double(maxSourcePixels) { throw Failure.tooManyPixels }
        guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else { throw Failure.unreadable }
        let px = Int(side)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 32) else { throw Failure.encodeFailed }
        rep.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        let scale = min(side / image.size.width, side / image.size.height)
        let w = image.size.width * scale, h = image.size.height * scale
        image.draw(in: NSRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { throw Failure.encodeFailed }
        do { return try store.store(png: png) } catch { throw Failure.store("\(error)") }
    }
}

/// Browser profile lists (read-only) for the editor and for launch-time checks.
@MainActor
enum BrowserProfiles {
    private static var cache: [String: (read: Date, profiles: [BrowserProfile])] = [:]
    /// Short cache so drawing keys doesn't re-read the browser's file every frame, while
    /// profile renames in the browser still show up within a couple of seconds.
    private static let cacheLifetime: TimeInterval = 2

    static func list(bundleIdentifier: String?) -> [BrowserProfile] {
        guard let bundleIdentifier, ProfiledBrowsers.isSupported(bundleIdentifier) else { return [] }
        if let hit = cache[bundleIdentifier], Date().timeIntervalSince(hit.read) < cacheLifetime { return hit.profiles }
        return read(bundleIdentifier)
    }

    /// Fresh read, bypassing the cache (used right before launching).
    static func exists(_ directory: String, bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier, ProfiledBrowsers.isSupported(bundleIdentifier) else { return false }
        return read(bundleIdentifier).contains { $0.directory == directory }
    }

    private static func read(_ bundleIdentifier: String) -> [BrowserProfile] {
        let profiles = ProfiledBrowsers.profiles(bundleIdentifier: bundleIdentifier)
        cache[bundleIdentifier] = (Date(), profiles)
        return profiles
    }

    /// Installed browsers that have at least one profile, for the Browser Profile key. `current` is the
    /// key's own browser, which may be somewhere macOS doesn't list (e.g. an external drive).
    static func installed(current: AppRef?) -> [(app: AppRef, name: String, profiles: [BrowserProfile])] {
        ProfiledBrowsers.bundleIdentifiers.compactMap { bid in
            let path = current?.bundleIdentifier == bid ? current?.path : nil
            guard let app = AppResolver.resolve(bundleIdentifier: bid, path: path) else { return nil }
            let profiles = list(bundleIdentifier: bid)
            return profiles.isEmpty ? nil : (AppRef(bundleIdentifier: bid, path: app.url.path), app.name, profiles)
        }
    }

    static func name(_ directory: String?, bundleIdentifier: String?) -> String? {
        guard let directory else { return nil }
        return list(bundleIdentifier: bundleIdentifier).first { $0.directory == directory }?.name
    }
}

import UniformTypeIdentifiers

/// `.deckmini` layout files (a ZIP inside; see `LayoutArchive`). Declared in Info.plist
/// (UTExportedTypeDeclarations) so Finder shows them as "DeckMini Layout".
enum LayoutFileType {
    static let identifier = "local.deckmini.layout"
}

/// Open-panel filter: folders and `.deckmini` files only.
final class LayoutFileFilter: NSObject, NSOpenSavePanelDelegate {
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            return url.pathExtension.lowercased() != "app" && url.pathExtension.lowercased() != "bundle"
        }
        return url.pathExtension.lowercased() == LayoutArchive.fileExtension
    }
}

/// What in an imported layout won't work on this Mac.
@MainActor
enum LayoutPortability {
    struct Report { var missingApps: [String]; var missingProfiles: Int }

    static func report(for config: DeckConfig) -> Report {
        var apps = Set<String>()
        var profiles = 0
        func check(_ ref: AppRef) {
            if AppResolver.resolve(bundleIdentifier: ref.bundleIdentifier, path: ref.path) == nil {
                apps.insert(ref.bundleIdentifier ?? (ref.path as NSString?)?.lastPathComponent ?? "an app")
            } else if let dir = ref.profileDirectory,
                      !BrowserProfiles.list(bundleIdentifier: ref.bundleIdentifier).contains(where: { $0.directory == dir }) {
                profiles += 1
            }
        }
        for slot in config.folders.flatMap({ $0.pages.flatMap(\.slots) }) {
            for action in slot.actions {
                switch action {
                case .openURL(_, let browser?): check(browser)
                case .openApplication(let bid, let path, let profile):
                    check(AppRef(bundleIdentifier: bid, path: path, profileDirectory: profile))
                default: break
                }
            }
            for case .appIcon(let ref)? in [slot.style.icon, slot.style.pressedIcon]
            where AppResolver.resolve(bundleIdentifier: ref.bundleIdentifier, path: ref.path) == nil {
                apps.insert(ref.bundleIdentifier ?? "an app")
            }
        }
        return Report(missingApps: apps.sorted(), missingProfiles: profiles)
    }

    /// Paths of apps the layout's keys would open that are not in a standard applications folder.
    static func appsInUnusualPlaces(_ config: DeckConfig) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let usual = ["/Applications/", "/System/", "\(home)/Applications/"]
        var paths = Set<String>()
        for action in config.folders.flatMap({ $0.pages.flatMap(\.slots) }).flatMap(\.actions) {
            let app: AppRef
            switch action {
            case .openURL(_, let browser?): app = browser
            case .openApplication(let bid, let path, _): app = AppRef(bundleIdentifier: bid, path: path)
            default: continue
            }
            guard let url = AppResolver.resolve(bundleIdentifier: app.bundleIdentifier, path: app.path)?.url else { continue }
            let real = url.resolvingSymlinksInPath().path
            if !usual.contains(where: real.hasPrefix) { paths.insert(LogRedactor.redactPath(real)) }
        }
        return paths.sorted()
    }
}
