import Foundation

/// Pure navigation state machine.
///
/// Rules (see docs/PLAN.md):
/// - Home (root) shows six action keys, one page, no navigation keys.
/// - Inside any other folder: key 0 is Back, key 3 toggles Page 1 ⇄ Page 2, keys 1,2,4,5 are slots.
/// - Entering a folder starts on Page 1.
/// - Back returns to the parent folder and restores the page the parent was on.
public struct DeckNavigator: Equatable, Sendable {
    /// A frame on the back stack: a folder and the page that was showing when we left it.
    public struct Frame: Equatable, Sendable {
        public var folderID: UUID
        public var page: PageIndex
    }

    public private(set) var config: DeckConfig
    /// Ancestors of the current folder; last element is the direct parent.
    public private(set) var backStack: [Frame] = []
    public private(set) var currentFolderID: UUID
    public private(set) var currentPage: PageIndex = .first

    public init(config: DeckConfig) {
        self.config = config
        self.currentFolderID = config.rootFolderID
    }

    public var isAtRoot: Bool { backStack.isEmpty }
    public var currentLayout: FolderLayout { config.layout(of: currentFolderID) }
    public var currentFolder: Folder? { config.folder(currentFolderID) }
    public var parentFolder: Folder? { backStack.last.flatMap { config.folder($0.folderID) } }

    /// Result of pressing a key.
    public enum Outcome: Equatable, Sendable {
        /// Navigation state changed (folder or page). Re-render.
        case navigated(NavigationEvent)
        /// A non-navigation action should be performed.
        case perform(Action, slot: Int)
        /// Nothing happens (empty slot, invalid key).
        case none
    }

    public enum NavigationEvent: Equatable, Sendable {
        case enteredFolder(UUID)
        case back(to: UUID, page: PageIndex)
        case pageChanged(PageIndex)
    }

    /// Handle a physical key press (0–5).
    public mutating func press(key: Int) -> Outcome {
        guard let role = currentLayout.role(ofKey: key) else { return .none }
        switch role {
        case .back:
            return goBack()
        case .pageToggle:
            currentPage = currentPage.toggled
            return .navigated(.pageChanged(currentPage))
        case .slot(let slot):
            guard let folder = currentFolder else { return .none }
            let action = folder.action(page: currentPage, slot: slot)
            switch action {
            case .empty:
                return .none
            case .openFolder(let id):
                return enter(folder: id)
            default:
                return .perform(action, slot: slot)
            }
        }
    }

    /// The action slot under a physical key right now, or nil for Back and Down/Up.
    public func slot(forKey key: Int) -> (key: Slot, index: Int)? {
        guard case .slot(let i)? = currentLayout.role(ofKey: key), let folder = currentFolder else { return nil }
        return (folder.slot(page: currentPage, slot: i), i)
    }

    public mutating func enter(folder id: UUID) -> Outcome {
        guard config.folder(id) != nil, id != currentFolderID, id != config.rootFolderID,
              !backStack.contains(where: { $0.folderID == id }) else { return .none }
        backStack.append(Frame(folderID: currentFolderID, page: currentPage))
        currentFolderID = id
        currentPage = .first
        return .navigated(.enteredFolder(id))
    }

    public mutating func goBack() -> Outcome {
        guard let frame = backStack.popLast() else { return .none }
        currentFolderID = frame.folderID
        currentPage = frame.page
        return .navigated(.back(to: frame.folderID, page: frame.page))
    }

    /// Replace the config (after an edit) while keeping position where still valid.
    /// Falls back to the deepest still-valid ancestor, or Home.
    public mutating func updateConfig(_ newConfig: DeckConfig) {
        config = newConfig
        let pages = Dictionary(backStack.map { ($0.folderID, $0.page) }, uniquingKeysWith: { $1 })
        while newConfig.path(to: currentFolderID) == nil {
            let frame = backStack.popLast() ?? Frame(folderID: newConfig.rootFolderID, page: .first)
            currentFolderID = frame.folderID
            currentPage = frame.page
        }
        // The folder may have been moved, so Back must follow the tree as it is now.
        backStack = (newConfig.path(to: currentFolderID) ?? []).dropLast().map { Frame(folderID: $0, page: pages[$0] ?? .first) }
        clampPage()
    }

    /// Jump directly to a folder/page (e.g. to mirror the editor). Rebuilds the back stack from the tree.
    public mutating func show(folder id: UUID, page: PageIndex) {
        guard let path = config.path(to: id) else { return }
        backStack = path.dropLast().map { Frame(folderID: $0, page: .first) }
        currentFolderID = id
        currentPage = page
        clampPage()
    }

    private mutating func clampPage() {
        if currentPage.rawValue >= currentLayout.pageCount { currentPage = .first }
    }

    /// What each physical key should display right now.
    public func keyFaces() -> [KeyFace] {
        let layout = currentLayout
        return (0..<DeckLayout.keyCount).map { key in
            switch layout.role(ofKey: key) {
            case .back:
                return .back(parentName: parentFolder?.name)
            case .pageToggle:
                return currentPage == .first ? .pageDown : .pageUp
            case .slot(let slot):
                return .slot(currentFolder?.slot(page: currentPage, slot: slot) ?? .empty, slot: slot)
            case nil:
                return .slot(.empty, slot: -1)
            }
        }
    }
}

/// Description of what a key shows; rendered by the platform layer.
public enum KeyFace: Equatable, Sendable {
    case back(parentName: String?)
    case pageDown
    case pageUp
    case slot(Slot, slot: Int)
}
