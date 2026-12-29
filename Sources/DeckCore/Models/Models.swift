import Foundation

/// Fixed geometry of the Stream Deck Mini.
///
/// ```
/// ┌────────┬────────┬────────┐
/// │ key 0  │ key 1  │ key 2  │
/// ├────────┼────────┼────────┤
/// │ key 3  │ key 4  │ key 5  │
/// └────────┴────────┴────────┘
/// ```
public enum DeckLayout {
    public static let keyCount = 6
    public static let columns = 3
    public static let rows = 2

    /// In nested folders: key 0 = Back, key 3 = page toggle.
    public static let backKey = 0
    public static let pageToggleKey = 3

    /// Role of a physical key.
    public enum KeyRole: Equatable, Sendable {
        case back
        case pageToggle
        case slot(Int)
    }
}

/// How a folder maps onto the six keys.
///
/// - `home` (the root folder): one page, all six keys are action slots, no navigation keys.
/// - `nested` (every other folder): two pages of four slots; key 0 = Back, key 3 = Down/Up.
public enum FolderLayout: Equatable, Sendable {
    case home
    case nested

    public var pageCount: Int { self == .home ? 1 : 2 }
    public var slotsPerPage: Int { self == .home ? 6 : 4 }
    public var capacity: Int { pageCount * slotsPerPage }
    public var pages: [PageIndex] { self == .home ? [.first] : [.first, .second] }

    /// Physical key for each slot index.
    public var slotKeys: [Int] { self == .home ? [0, 1, 2, 3, 4, 5] : [1, 2, 4, 5] }

    public func role(ofKey key: Int) -> DeckLayout.KeyRole? {
        guard (0..<DeckLayout.keyCount).contains(key) else { return nil }
        if self == .nested {
            if key == DeckLayout.backKey { return .back }
            if key == DeckLayout.pageToggleKey { return .pageToggle }
        }
        return slotKeys.firstIndex(of: key).map { .slot($0) }
    }

    public func key(forSlot slot: Int) -> Int? {
        slotKeys.indices.contains(slot) ? slotKeys[slot] : nil
    }

    public func contains(page: PageIndex, slot: Int) -> Bool {
        page.rawValue < pageCount && (0..<slotsPerPage).contains(slot)
    }

    public func blankPages() -> [Page] {
        Array(repeating: Page(count: slotsPerPage), count: pageCount)
    }
}

/// Limits on how folders may be nested.
///
/// Home is depth 0. At the default limit of 2, the deepest keys are
/// Home → folder → subfolder; those subfolders are leaves.
public enum FolderPolicy {
    public static let maxDepth = 2

    /// Largest number of action keys reachable when every slot above the deepest level is a
    /// folder: 6 × 8^2 = 384 for the default limit.
    public static var maxActionSlots: Int {
        var slots = DeckLayout.keyCount
        for _ in 0..<maxDepth { slots *= FolderLayout.nested.capacity }
        return slots
    }

    /// User-facing name for a level: Home, Folder, or Subfolder.
    public static func term(forDepth depth: Int) -> String {
        switch depth {
        case 0: return "Home"
        case 1: return "Folder"
        default: return "Subfolder"
        }
    }

    /// Label for the command that creates a folder inside `parentDepth`.
    public static func creationLabel(forParentDepth depth: Int) -> String {
        switch depth {
        case 0: return "New Folder"
        case 1: return "New Subfolder"
        default: return "Subfolder Limit Reached"
        }
    }
}

/// Which of the two pages of a folder is shown.
public enum PageIndex: Int, Codable, Sendable, CaseIterable, Hashable {
    case first = 0
    case second = 1

    public var toggled: PageIndex { self == .first ? .second : .first }
    public var displayName: String { self == .first ? "Page 1" : "Page 2" }
}

/// Reference to an installed application (`.app` bundle).
public struct AppRef: Codable, Equatable, Hashable, Sendable {
    public var bundleIdentifier: String?
    public var path: String?
    /// Supported browsers only (see `ProfiledBrowsers`): the profile to open in, e.g. `Profile 1`
    /// (Chrome) or `Profiles/ab12cd34.Work` (Waterfox). nil = the browser's last-used profile.
    public var profileDirectory: String?

    public init(bundleIdentifier: String?, path: String?, profileDirectory: String? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.path = path
        self.profileDirectory = profileDirectory
    }

    /// Same app (by bundle ID when both have one, else by path) and same profile.
    public func sameTarget(as other: AppRef) -> Bool {
        guard profileDirectory == other.profileDirectory else { return false }
        if let a = bundleIdentifier, let b = other.bundleIdentifier { return a == b }
        return path != nil && path == other.path
    }
}

/// A single action bound to an editable slot.
public enum Action: Equatable, Hashable, Sendable {
    /// Open a web/mail link, optionally with a specific browser instead of the default.
    case openURL(URL, browser: AppRef? = nil)
    /// An application identified by bundle identifier (preferred) and/or an absolute `.app` path.
    case openApplication(bundleIdentifier: String?, path: String?, profile: String? = nil)
    case toggleMicrophoneMute
    case openFolder(UUID)
    /// Hide the app this key's other action opens, or bring it back if it is hidden.
    case minimize
    /// Quit the app this key's other action opens.
    case quit
    case empty

    public var isEmpty: Bool { if case .empty = self { return true } else { return false } }

    public var folderID: UUID? { if case .openFolder(let id) = self { return id } else { return nil } }

    /// Opens an app or a link, so `minimize` and `quit` have something to act on.
    public var opensApp: Bool {
        switch self {
        case .openURL, .openApplication: return true
        case .toggleMicrophoneMute, .openFolder, .minimize, .quit, .empty: return false
        }
    }

    /// Acts on the app that another action of the same key opens.
    public var controlsApp: Bool { self == .minimize || self == .quit }

    /// Stable machine-readable name used in config JSON and logs.
    public var typeName: String {
        switch self {
        case .openURL: return "open_url"
        case .openApplication: return "open_application"
        case .toggleMicrophoneMute: return "toggle_mic_mute"
        case .openFolder: return "open_folder"
        case .minimize: return "minimize"
        case .quit: return "quit"
        case .empty: return "empty"
        }
    }
}

extension Action: Codable {
    private enum CodingKeys: String, CodingKey { case type, url, browser, bundleIdentifier, path, profileDirectory, folder }

    public init(from decoder: Decoder) throws {
        // A JSON null slot decodes as `.empty`.
        if let single = try? decoder.singleValueContainer(), single.decodeNil() {
            self = .empty
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "open_url":
            let raw = try c.decode(String.self, forKey: .url)
            guard let url = URL(string: raw) else {
                throw DecodingError.dataCorruptedError(forKey: .url, in: c, debugDescription: "Invalid URL")
            }
            self = .openURL(url, browser: try c.decodeIfPresent(AppRef.self, forKey: .browser))
        case "open_application":
            self = .openApplication(
                bundleIdentifier: try c.decodeIfPresent(String.self, forKey: .bundleIdentifier),
                path: try c.decodeIfPresent(String.self, forKey: .path),
                profile: try c.decodeIfPresent(String.self, forKey: .profileDirectory))
        case "toggle_mic_mute":
            self = .toggleMicrophoneMute
        case "open_folder":
            self = .openFolder(try c.decode(UUID.self, forKey: .folder))
        case "minimize":
            self = .minimize
        case "quit":
            self = .quit
        case "empty":
            self = .empty
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown action type '\(type)'")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(typeName, forKey: .type)
        switch self {
        case .openURL(let url, let browser):
            try c.encode(url.absoluteString, forKey: .url)
            try c.encodeIfPresent(browser, forKey: .browser)
        case .openApplication(let bundleIdentifier, let path, let profile):
            try c.encodeIfPresent(bundleIdentifier, forKey: .bundleIdentifier)
            try c.encodeIfPresent(path, forKey: .path)
            try c.encodeIfPresent(profile, forKey: .profileDirectory)
        case .openFolder(let id):
            try c.encode(id, forKey: .folder)
        case .toggleMicrophoneMute, .minimize, .quit, .empty:
            break
        }
    }
}

/// An 8-bit RGB colour.
public struct KeyColor: Codable, Equatable, Hashable, Sendable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8
    public init(r: UInt8, g: UInt8, b: UInt8) { self.r = r; self.g = g; self.b = b }
}

/// Picture shown on a key.
public enum KeyIcon: Equatable, Hashable, Sendable {
    /// A built-in system symbol by name (e.g. `play.rectangle.fill`).
    case symbol(String)
    /// The icon of an installed application (e.g. Google Chrome).
    case appIcon(AppRef)
    /// An image the user imported; stored in DeckMini's own `icons/` folder under this id.
    case image(id: String)
    /// No picture (label only).
    case none
}

extension KeyIcon: Codable {
    private enum CodingKeys: String, CodingKey { case kind, name, app, id }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "symbol": self = .symbol(try c.decode(String.self, forKey: .name))
        case "app_icon": self = .appIcon(try c.decode(AppRef.self, forKey: .app))
        case "image": self = .image(id: try c.decode(String.self, forKey: .id))
        case "none": self = .none
        case let k: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown icon kind '\(k)'")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .symbol(let n): try c.encode("symbol", forKey: .kind); try c.encode(n, forKey: .name)
        case .appIcon(let a): try c.encode("app_icon", forKey: .kind); try c.encode(a, forKey: .app)
        case .image(let id): try c.encode("image", forKey: .kind); try c.encode(id, forKey: .id)
        case .none: try c.encode("none", forKey: .kind)
        }
    }
}

/// Optional appearance overrides for a key. `nil` fields mean "automatic".
///
/// Turning a label or colour *off* sets a flag instead of erasing the value, so turning it back
/// on restores what the user had chosen.
public struct KeyStyle: Codable, Equatable, Hashable, Sendable {
    /// Custom label text (nil = automatic label).
    public var title: String?
    /// true = show no label at all (the custom `title`, if any, is kept for later).
    public var labelHidden: Bool?
    /// The icon normally shown.
    public var icon: KeyIcon?
    /// Optional icon shown only while the key is held down. nil = the normal icon
    /// (microphone keys keep changing with their live mute state).
    public var pressedIcon: KeyIcon?
    /// Custom background colour (kept even while switched off).
    public var background: KeyColor?
    /// true = custom colour switched off; the automatic colour is used.
    public var backgroundDisabled: Bool?

    public init(title: String? = nil, labelHidden: Bool? = nil, icon: KeyIcon? = nil,
                pressedIcon: KeyIcon? = nil,
                background: KeyColor? = nil, backgroundDisabled: Bool? = nil) {
        self.title = title; self.labelHidden = labelHidden; self.icon = icon; self.pressedIcon = pressedIcon
        self.background = background; self.backgroundDisabled = backgroundDisabled
    }

    public var showsLabel: Bool { labelHidden != true }
    /// The custom colour if it is switched on.
    public var activeBackground: KeyColor? { backgroundDisabled == true ? nil : background }
    /// The label to draw: nil = automatic, "" = none.
    public var effectiveTitle: String? { showsLabel ? title : "" }

    public var isDefault: Bool {
        title == nil && labelHidden != true && icon == nil && pressedIcon == nil && background == nil
    }
    public static let automatic = KeyStyle()

    /// Drop image references whose files were not present in an imported layout.
    public mutating func removeMissingImages(_ missing: Set<String>) {
        if case .image(let id)? = icon, missing.contains(id) { icon = nil }
        if case .image(let id)? = pressedIcon, missing.contains(id) { pressedIcon = nil }
    }
}

/// The ways to use a key.
public enum KeyTrigger: String, Sendable, CaseIterable { case tap, double, hold }

/// One slot: an action, optional appearance, and optional extra actions for double tap and hold.
///
/// JSON: the action's fields with optional `"style"`, `"double"` and `"hold"` objects alongside (the
/// last two are actions), e.g.
/// `{"type":"open_url","url":"https://youtube.com","style":{"icon":{"kind":"image","id":"…"}}}`.
public struct Slot: Equatable, Hashable, Sendable {
    public var action: Action
    public var style: KeyStyle
    /// Extra actions; nil = none. Never a folder: a folder has exactly one key.
    public var double: Action?
    public var hold: Action?

    public init(_ action: Action = .empty, style: KeyStyle = .automatic, double: Action? = nil, hold: Action? = nil) {
        self.action = action
        self.style = style
        self.double = double
        self.hold = hold
    }

    /// The action for a trigger. Setting nil on `tap` makes the key empty.
    public subscript(trigger: KeyTrigger) -> Action? {
        get {
            switch trigger {
            case .tap: return action
            case .double: return double
            case .hold: return hold
            }
        }
        set {
            switch trigger {
            case .tap: action = newValue ?? .empty
            case .double: double = newValue
            case .hold: hold = newValue
            }
        }
    }

    /// Everything this key can do.
    public var actions: [Action] { KeyTrigger.allCases.compactMap { self[$0] } }
    /// The action that opens an app or link, which `minimize` and `quit` on the same key act on.
    public var opener: Action? { actions.first(where: \.opensApp) }
    /// What the key looks like: a key that minimizes or quits an app on tap shows that app.
    public var faceAction: Action { action.controlsApp ? opener ?? action : action }

    /// Remove extra `minimize`/`quit` actions that have nothing left to act on.
    mutating func dropUnusableExtras() {
        guard opener == nil else { return }
        if double?.controlsApp == true { double = nil }
        if hold?.controlsApp == true { hold = nil }
    }

    public static let empty = Slot()
    public var isEmpty: Bool { action.isEmpty }
}

extension Slot: Codable {
    private enum ExtraKeys: String, CodingKey { case style, double, hold }

    public init(from decoder: Decoder) throws {
        action = try Action(from: decoder)
        if case .empty = action {
            style = .automatic
            double = nil
            hold = nil
        } else {
            let c = try decoder.container(keyedBy: ExtraKeys.self)
            style = try c.decodeIfPresent(KeyStyle.self, forKey: .style) ?? .automatic
            func extra(_ key: ExtraKeys) throws -> Action? {
                let a = try c.decodeIfPresent(Action.self, forKey: key)
                return a?.isEmpty == true ? nil : a
            }
            double = try extra(.double)
            hold = try extra(.hold)
        }
    }

    public func encode(to encoder: Encoder) throws {
        try action.encode(to: encoder)
        guard !action.isEmpty else { return }
        var c = encoder.container(keyedBy: ExtraKeys.self)
        if !style.isDefault { try c.encode(style, forKey: .style) }
        try c.encodeIfPresent(double, forKey: .double)
        try c.encodeIfPresent(hold, forKey: .hold)
    }
}

/// One page of slots (4 in nested folders, 6 on Home).
public struct Page: Codable, Equatable, Hashable, Sendable {
    public var slots: [Slot]

    public init(slots: [Slot]) { self.slots = slots }
    public init(count: Int) { self.slots = Array(repeating: .empty, count: count) }
}

/// A folder. Its shape (pages × slots) depends on its `FolderLayout`.
public struct Folder: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var pages: [Page]

    public init(id: UUID = UUID(), name: String, layout: FolderLayout = .nested) {
        self.id = id
        self.name = name
        self.pages = layout.blankPages()
    }

    public init(id: UUID, name: String, pages: [Page]) {
        self.id = id; self.name = name; self.pages = pages
    }

    public subscript(page: PageIndex) -> Page {
        get { pages[page.rawValue] }
        set { pages[page.rawValue] = newValue }
    }

    public func slot(page: PageIndex, slot: Int) -> Slot {
        guard pages.indices.contains(page.rawValue), pages[page.rawValue].slots.indices.contains(slot) else { return .empty }
        return pages[page.rawValue].slots[slot]
    }

    public func action(page: PageIndex, slot: Int) -> Action { self.slot(page: page, slot: slot).action }

    /// IDs of folders this folder links to directly, in slot order.
    public var childFolderIDs: [UUID] { pages.flatMap(\.slots).compactMap(\.action.folderID) }

    public var usedSlotCount: Int { pages.flatMap(\.slots).filter { !$0.isEmpty }.count }
}

/// Root of the persisted configuration.
///
/// Folders are stored as a flat list and linked into a tree by `.openFolder(UUID)` actions.
/// `ConfigValidator` enforces that the links form a proper tree rooted at `rootFolderID`
/// (every non-root folder referenced exactly once, no cycles, no dangling references).
public struct DeckConfig: Codable, Equatable, Sendable {
    /// v1: every folder 2×4. v2: Home is 1×6 with no navigation keys; slots carry an optional style.
    /// v3: browsers/apps may name a Chromium profile (`profileDirectory`).
    /// v4: a key may name an alternate `pressedIcon` shown while it is held.
    /// (Waterfox profiles also use `profileDirectory`; the document's shape did not change for them.)
    /// v5: a key may have a second action, `hold`, for press-and-hold.
    /// v6: the `minimize` action, which became the default hold for keys that open an app or link.
    /// v7: `double` (double tap) and the `quit` action; such keys now default to double tap =
    /// minimize and hold = quit.
    /// v8: `doubleTapMs`.
    public static let currentVersion = 8

    public static let defaultDoubleTapMs = 300
    public static let doubleTapRange = 200...1500

    public var version: Int
    public var rootFolderID: UUID
    public var folders: [Folder]
    /// Key brightness, 0–100. Applied if the device supports it.
    public var brightness: Int
    /// Milliseconds a key with a double-tap action waits for the second tap.
    public var doubleTapMs: Int

    public init(version: Int = DeckConfig.currentVersion, rootFolderID: UUID, folders: [Folder], brightness: Int = 70,
                doubleTapMs: Int = DeckConfig.defaultDoubleTapMs) {
        self.version = version
        self.rootFolderID = rootFolderID
        self.folders = folders
        self.brightness = brightness
        self.doubleTapMs = doubleTapMs
    }

    /// A fresh config with an empty Home folder.
    public static func makeDefault() -> DeckConfig {
        let root = Folder(name: "Home", layout: .home)
        return DeckConfig(rootFolderID: root.id, folders: [root])
    }

    public func folder(_ id: UUID) -> Folder? { folders.first { $0.id == id } }

    public var root: Folder? { folder(rootFolderID) }

    public func index(of id: UUID) -> Int? { folders.firstIndex { $0.id == id } }

    public func layout(of id: UUID) -> FolderLayout { id == rootFolderID ? .home : .nested }

    /// Parent folder of `id`, or nil for the root / unlinked folders.
    public func parent(of id: UUID) -> Folder? {
        folders.first { $0.childFolderIDs.contains(id) }
    }

    /// Folder IDs from root to `id` inclusive, or nil if not reachable.
    public func path(to id: UUID) -> [UUID]? {
        var path = [id]
        var current = id
        var guardCount = 0
        while current != rootFolderID {
            guard let p = parent(of: current), guardCount < folders.count else { return nil }
            path.insert(p.id, at: 0)
            current = p.id
            guardCount += 1
        }
        return path
    }

    /// Nesting depth: Home is 0, a folder directly on Home is 1, etc.
    public func depth(of id: UUID) -> Int? {
        path(to: id).map { $0.count - 1 }
    }

    /// Point keys at renamed images (old id → new id).
    public mutating func renameImages(_ names: [String: String]) {
        guard !names.isEmpty else { return }
        func renamed(_ icon: KeyIcon?) -> KeyIcon? {
            if case .image(let id)? = icon, let new = names[id] { return .image(id: new) }
            return icon
        }
        for fi in folders.indices {
            for pi in folders[fi].pages.indices {
                for si in folders[fi].pages[pi].slots.indices {
                    let style = folders[fi].pages[pi].slots[si].style
                    folders[fi].pages[pi].slots[si].style.icon = renamed(style.icon)
                    folders[fi].pages[pi].slots[si].style.pressedIcon = renamed(style.pressedIcon)
                }
            }
        }
    }

    /// Every imported image id referenced by any key.
    public var referencedImageIDs: Set<String> {
        var ids = Set<String>()
        for folder in folders {
            for page in folder.pages {
                for slot in page.slots {
                    if case .image(let id)? = slot.style.icon { ids.insert(id) }
                    if case .image(let id)? = slot.style.pressedIcon { ids.insert(id) }
                }
            }
        }
        return ids
    }
}
