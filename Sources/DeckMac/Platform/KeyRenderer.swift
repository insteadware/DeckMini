import AppKit
import DeckCore
import DeckHID

/// Everything needed to draw one key. Built on the main actor from config + live state.
struct KeyAppearance: Hashable {
    var title: String
    var symbol: String?
    /// Path of an .app whose Finder icon is drawn instead of a symbol.
    var appIconPath: String?
    /// Path of an imported PNG in DeckMini's icons folder.
    var imagePath: String?
    var background: NSColor
    var foreground: NSColor = .white
    var dimmed = false
    var isNavigation = false
    /// Drawn with a slight highlight while the physical key is held.
    var pressed = false

    static let blank = KeyAppearance(title: "", symbol: nil, background: .black)
}

@MainActor
enum KeyPresentation {
    static func appearance(for face: KeyFace, config: DeckConfig, micStatus: MicStatus,
                           icons: IconStore?, pressed: Bool = false) -> KeyAppearance {
        let navColor = NSColor(calibratedWhite: 0.18, alpha: 1)
        switch face {
        case .back(let parentName):
            return KeyAppearance(title: parentName ?? "Back", symbol: "chevron.backward", background: navColor,
                                 isNavigation: true, pressed: pressed)
        case .pageDown:
            return KeyAppearance(title: "Down", symbol: "chevron.down", background: navColor,
                                 isNavigation: true, pressed: pressed)
        case .pageUp:
            return KeyAppearance(title: "Up", symbol: "chevron.up", background: navColor,
                                 isNavigation: true, pressed: pressed)
        case .slot(let slot, _):
            return appearance(for: slot, config: config, micStatus: micStatus, icons: icons, pressed: pressed)
        }
    }

    /// Automatic look for the action, then the user's style overrides on top.
    static func appearance(for slot: Slot, config: DeckConfig, micStatus: MicStatus,
                           icons: IconStore?, pressed: Bool = false) -> KeyAppearance {
        var a = automatic(for: slot.faceAction, config: config, micStatus: micStatus)
        guard !slot.isEmpty else { return a }
        let style = slot.style
        if let title = style.effectiveTitle { a.title = title }
        if let bg = style.activeBackground {
            a.background = NSColor(srgbRed: CGFloat(bg.r) / 255, green: CGFloat(bg.g) / 255, blue: CGFloat(bg.b) / 255, alpha: 1)
            a.foreground = bg.prefersDarkText ? .black : .white
        }
        if let icon = style.icon { apply(icon, to: &a, icons: icons) }
        if pressed {
            if let icon = style.pressedIcon { apply(icon, to: &a, icons: icons) }
            a.pressed = true
        }
        return a
    }

    /// Replace the glyph on an appearance. A missing app or image falls back to a visible
    /// placeholder symbol, matching how the automatic icons behave.
    private static func apply(_ icon: KeyIcon, to a: inout KeyAppearance, icons: IconStore?) {
        a.symbol = nil; a.appIconPath = nil; a.imagePath = nil
        switch icon {
        case .symbol(let name):
            a.symbol = name
        case .appIcon(let app):
            a.appIconPath = AppResolver.resolve(bundleIdentifier: app.bundleIdentifier, path: app.path)?.url.path
            if a.appIconPath == nil { a.symbol = "app.dashed" }
        case .image(let id):
            if let url = icons?.url(for: id), FileManager.default.fileExists(atPath: url.path) {
                a.imagePath = url.path
            } else {
                a.symbol = "photo.badge.exclamationmark"
            }
        case .none:
            break
        }
    }

    static func automatic(for action: Action, config: DeckConfig, micStatus: MicStatus) -> KeyAppearance {
        switch action {
        case .empty:
            return .blank
        case .openURL(let url, let browser):
            var host = url.host ?? url.absoluteString
            if url.scheme == "mailto" { host = "Mail" }
            if host.hasPrefix("www.") { host.removeFirst(4) }
            // With a chosen browser, show that browser's icon by default.
            let browserPath = browser.flatMap { AppResolver.resolve(bundleIdentifier: $0.bundleIdentifier, path: $0.path)?.url.path }
            return KeyAppearance(title: host, symbol: browserPath != nil ? nil : (url.scheme == "mailto" ? "envelope.fill" : "globe"),
                                 appIconPath: browserPath,
                                 background: NSColor(calibratedRed: 0.10, green: 0.32, blue: 0.62, alpha: 1))
        case .openApplication(let bid, let path, let profile):
            let resolved = AppResolver.resolve(bundleIdentifier: bid, path: path)
            var title = resolved?.name ?? (bid ?? "App")
            // A browser profile key reads as the profile name, e.g. "Work".
            if let profile { title = BrowserProfiles.name(profile, bundleIdentifier: bid) ?? title }
            return KeyAppearance(title: title, symbol: resolved == nil ? "app.dashed" : nil,
                                 appIconPath: resolved?.url.path,
                                 background: NSColor(calibratedWhite: 0.08, alpha: 1))
        case .toggleMicrophoneMute:
            switch micStatus {
            case .muted:
                return KeyAppearance(title: "Muted", symbol: "mic.slash.fill",
                                     background: NSColor(calibratedRed: 0.75, green: 0.12, blue: 0.12, alpha: 1))
            case .live:
                return KeyAppearance(title: "Mic On", symbol: "mic.fill",
                                     background: NSColor(calibratedRed: 0.10, green: 0.45, blue: 0.22, alpha: 1))
            case .unsupported:
                return KeyAppearance(title: "Unsupported", symbol: "mic.badge.xmark", background: .darkGray)
            case .noInputDevice:
                return KeyAppearance(title: "No Mic", symbol: "mic.slash", background: .darkGray)
            case .error:
                return KeyAppearance(title: "Mic Error", symbol: "exclamationmark.triangle.fill", background: .darkGray)
            }
        case .minimize:
            return KeyAppearance(title: "Minimize", symbol: "minus.rectangle", background: .darkGray)
        case .quit:
            return KeyAppearance(title: "Quit", symbol: "power", background: .darkGray)
        case .openFolder(let id):
            return KeyAppearance(title: config.folder(id)?.name ?? "Folder", symbol: "folder.fill",
                                 background: NSColor(calibratedRed: 0.55, green: 0.38, blue: 0.08, alpha: 1))
        }
    }
}

extension KeyColor {
    /// Light backgrounds get black text/symbols for contrast.
    var prefersDarkText: Bool { 0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b) > 160 }
}

/// Draws key appearances with AppKit into an exact-size bitmap.
/// The same code produces the on-screen preview and the device image, so they match.
@MainActor
enum KeyRenderer {
    /// An app's icon. Safari in Applications is a link, and a link's icon has an arrow on it.
    static func appIcon(_ path: String) -> NSImage {
        NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
    }

    static func bitmap(_ a: KeyAppearance, pixels: Int) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)!
        rep.size = NSSize(width: pixels, height: pixels)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let s = CGFloat(pixels)
        let rect = NSRect(x: 0, y: 0, width: s, height: s)

        a.background.setFill()
        rect.fill()

        let hasGlyph = a.symbol != nil || a.appIconPath != nil || a.imagePath != nil
        let glyphSize = s * (a.title.isEmpty ? (a.imagePath != nil ? 0.78 : 0.55) : 0.46)
        let glyphRect = NSRect(x: (s - glyphSize) / 2, y: a.title.isEmpty ? (s - glyphSize) / 2 : s * 0.40,
                               width: glyphSize, height: glyphSize)

        if let path = a.imagePath, let img = NSImage(contentsOfFile: path) {
            let sz = img.size
            if sz.width > 0, sz.height > 0 {
                let scale = min(glyphRect.width / sz.width, glyphRect.height / sz.height)
                let w = sz.width * scale, h = sz.height * scale
                img.draw(in: NSRect(x: glyphRect.midX - w / 2, y: glyphRect.midY - h / 2, width: w, height: h),
                         from: .zero, operation: .sourceOver, fraction: 1)
            }
        } else if let path = a.appIconPath {
            appIcon(path).draw(in: glyphRect, from: .zero, operation: .sourceOver, fraction: 1)
        } else if let symbol = a.symbol,
                  let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: glyphSize * 0.8, weight: .semibold)
                .applying(.preferringMonochrome())
            if let img = base.withSymbolConfiguration(config) {
                let sz = img.size
                let scale = min(glyphRect.width / sz.width, glyphRect.height / sz.height)
                let w = sz.width * scale, h = sz.height * scale
                let target = NSRect(x: glyphRect.midX - w / 2, y: glyphRect.midY - h / 2, width: w, height: h)
                // Tint the finished shape. Palette colors would also fill its cut-outs, like the play
                // triangle in "play.rectangle.fill".
                let context = NSGraphicsContext.current?.cgContext
                context?.beginTransparencyLayer(auxiliaryInfo: nil)
                img.draw(in: target)
                a.foreground.setFill()
                target.fill(using: .sourceIn)
                context?.endTransparencyLayer()
            }
        }

        if !a.title.isEmpty {
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            para.lineBreakMode = .byTruncatingTail
            let font = NSFont.systemFont(ofSize: s * (hasGlyph ? 0.16 : 0.2), weight: .semibold)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: a.foreground, .paragraphStyle: para]
            let textRect = hasGlyph
                ? NSRect(x: s * 0.05, y: s * 0.10, width: s * 0.9, height: font.pointSize * 1.3)
                : NSRect(x: s * 0.05, y: (s - font.pointSize * 1.3) / 2, width: s * 0.9, height: font.pointSize * 1.3)
            (a.title as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        }

        if a.pressed {
            NSColor.white.withAlphaComponent(0.10).setFill()
            rect.fill(using: .sourceOver)
        }
        if a.dimmed {
            NSColor.black.withAlphaComponent(0.6).setFill()
            rect.fill(using: .sourceOver)
        }
        return rep
    }

    private struct CacheKey: Hashable { let appearance: KeyAppearance; let pixels: Int }
    private static var previewCache: [CacheKey: NSImage] = [:]
    private static let previewCacheLimit = 256

    /// Preview image, cached by appearance so re-rendering the editor (e.g. on every
    /// selection change) does not redraw unchanged keys.
    static func nsImage(_ a: KeyAppearance, pixels: Int = 192) -> NSImage {
        let key = CacheKey(appearance: a, pixels: pixels)
        if let cached = previewCache[key] { return cached }
        let rep = bitmap(a, pixels: pixels)
        let img = NSImage(size: NSSize(width: pixels / 2, height: pixels / 2))
        img.addRepresentation(rep)
        if previewCache.count >= previewCacheLimit { previewCache.removeAll() }
        previewCache[key] = img
        return img
    }

    // At most 1.2 MiB of raw RGB. Pressed state, labels and mic status
    // contribute to the appearance. Forget file-backed icons after edits.
    private static var deviceCache: [KeyAppearance: RGBImage] = [:]
    static func clearImageCaches() {
        deviceCache.removeAll()
        previewCache.removeAll()
    }

    /// 80×80 RGB for the device (orientation is applied later by `KeyImageEncoder`).
    static func deviceImage(_ a: KeyAppearance) -> RGBImage {
        if let image = deviceCache[a] { return image }
        let w = StreamDeckMiniProtocol.imageWidth
        let rep = bitmap(a, pixels: w)
        var px = [UInt8](repeating: 0, count: w * w * 3)
        guard let data = rep.bitmapData else { return RGBImage(width: w, height: w) }
        let bpr = rep.bytesPerRow
        for y in 0..<w {
            for x in 0..<w {
                let s = y * bpr + x * 4, d = (y * w + x) * 3
                px[d] = data[s]; px[d + 1] = data[s + 1]; px[d + 2] = data[s + 2]
            }
        }
        let image = RGBImage(width: w, height: w, pixels: px)
        if deviceCache.count >= 64 { deviceCache.removeAll(keepingCapacity: true) }
        deviceCache[a] = image
        return image
    }
}

/// Resolves application actions to an on-disk .app. Never executes anything.
/// Results are cached because LaunchServices lookups are slow enough to be felt when the
/// editor redraws; `clearCache()` runs whenever the config changes. "Not found" is only remembered
/// briefly, so an app installed later is picked up, and launching always looks again.
@MainActor
enum AppResolver {
    struct Resolved { var url: URL; var name: String }
    private struct Key: Hashable { let bundleIdentifier: String?; let path: String? }
    private static var cache: [Key: (result: Resolved?, read: Date)] = [:]

    static func clearCache() { cache.removeAll() }

    static func resolve(bundleIdentifier: String?, path: String?, fresh: Bool = false) -> Resolved? {
        let key = Key(bundleIdentifier: bundleIdentifier, path: path)
        if !fresh, let hit = cache[key], hit.result != nil || Date().timeIntervalSince(hit.read) < 5 { return hit.result }
        let result = lookup(bundleIdentifier: bundleIdentifier, path: path)
        cache[key] = (result, Date())
        return result
    }

    private static func lookup(bundleIdentifier: String?, path: String?) -> Resolved? {
        let bid = bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 }
        // The exact app that was chosen, as long as it is still that app.
        if let path, path.hasSuffix(".app") || path.hasSuffix(".app/"), FileManager.default.fileExists(atPath: path) {
            let url = URL(fileURLWithPath: path)
            if bid == nil || Bundle(url: url)?.bundleIdentifier == bid { return Resolved(url: url, name: displayName(url)) }
        }
        // Moved, or a layout from another Mac: wherever that app is installed here.
        guard let bid, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) else { return nil }
        return Resolved(url: url, name: displayName(url))
    }

    nonisolated static func displayName(_ url: URL) -> String {
        FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}
