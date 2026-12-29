import Foundation

/// Editing operations used by the UIs. Each keeps the folder tree valid.
public enum ConfigEditError: Error, Equatable, Sendable {
    case folderNotFound
    case slotOutOfRange
    case cannotDeleteRoot
    case slotOccupied
    case slotEmpty
    case invalidAction(String)
    case invalidStyle(String)
    case emptyName
    case folderFull
    case folderDepthLimit
}

extension DeckConfig {
    private func checkSlot(_ id: UUID, _ page: PageIndex, _ slot: Int) throws -> Int {
        guard let fi = index(of: id) else { throw ConfigEditError.folderNotFound }
        guard layout(of: id).contains(page: page, slot: slot) else { throw ConfigEditError.slotOutOfRange }
        return fi
    }

    /// Set the action of a slot. The slot's style is kept when the action type is unchanged
    /// (e.g. editing a URL) and reset otherwise.
    public mutating func setAction(_ action: Action, folder id: UUID, page: PageIndex, slot: Int) throws {
        let fi = try checkSlot(id, page, slot)
        if case .openFolder = action {
            throw ConfigEditError.invalidAction("use createSubfolder to add folder links")
        }
        if case .failure(let e) = ActionValidator.validate(action, in: self) {
            throw ConfigEditError.invalidAction(e.code)
        }
        let old = folders[fi][page].slots[slot]
        let keepStyle = old.action.typeName == action.typeName
        var new = old
        new.action = action
        if !keepStyle { new.style = .automatic }
        if action.isEmpty {
            new.double = nil
            new.hold = nil
        } else if action.opensApp, !old.action.opensApp {
            // The defaults for a key that opens something; choosing None later sticks.
            if new.double == nil { new.double = .minimize }
            if new.hold == nil { new.hold = .quit }
        }
        new.dropUnusableExtras()
        if case .failure(let e) = ActionValidator.validateAppControl(new) { throw ConfigEditError.invalidAction(e.code) }
        folders[fi][page].slots[slot] = new
        if case .openFolder(let child) = old.action { removeFolderTree(child) }
    }

    /// Change how a non-empty key looks.
    public mutating func setStyle(_ style: KeyStyle, folder id: UUID, page: PageIndex, slot: Int) throws {
        let fi = try checkSlot(id, page, slot)
        guard !folders[fi][page].slots[slot].isEmpty else { throw ConfigEditError.slotEmpty }
        if case .failure(let e) = StylePolicy.validate(style) { throw ConfigEditError.invalidStyle(e.code) }
        folders[fi][page].slots[slot].style = style
    }

    /// Set or remove (nil) a non-empty key's double-tap or hold action.
    public mutating func setExtra(_ action: Action?, on trigger: KeyTrigger, folder id: UUID, page: PageIndex, slot: Int) throws {
        precondition(trigger != .tap, "use setAction")
        let fi = try checkSlot(id, page, slot)
        var new = folders[fi][page].slots[slot]
        guard !new.isEmpty else { throw ConfigEditError.slotEmpty }
        if let action, case .failure(let e) = ActionValidator.validateExtra(action) {
            throw ConfigEditError.invalidAction(e.code)
        }
        new[trigger] = action
        if case .failure(let e) = ActionValidator.validateAppControl(new) { throw ConfigEditError.invalidAction(e.code) }
        folders[fi][page].slots[slot] = new
    }

    /// Give a key the double-tap and hold actions of another version of it (e.g. after it became a
    /// folder), leaving out those that no longer have an app to act on.
    public mutating func copyExtras(from old: Slot, folder id: UUID, page: PageIndex, slot: Int) throws {
        let fi = try checkSlot(id, page, slot)
        var new = folders[fi][page].slots[slot]
        guard !new.isEmpty else { throw ConfigEditError.slotEmpty }
        new.double = old.double
        new.hold = old.hold
        new.dropUnusableExtras()
        folders[fi][page].slots[slot] = new
    }

    /// Make a trigger minimize or quit the app the key opens. If that trigger is the one that opens
    /// it, opening moves to the trigger that had `control` (the two trade places), else to a free one.
    public mutating func setAppControl(_ control: Action, on trigger: KeyTrigger, folder id: UUID, page: PageIndex, slot: Int) throws {
        precondition(control.controlsApp)
        let fi = try checkSlot(id, page, slot)
        var new = folders[fi][page].slots[slot]
        let others = [KeyTrigger.hold, .double, .tap].filter { $0 != trigger }
        if !others.contains(where: { new[$0]?.opensApp == true }) {
            // Never overwrite an unrelated action on another trigger.
            guard let opener = new[trigger], opener.opensApp,
                  let free = others.first(where: { new[$0] == control }) ?? others.first(where: { new[$0] == nil })
            else { throw ConfigEditError.invalidAction(ActionValidationError.needsOpener.code) }
            new[free] = opener
        }
        new[trigger] = control
        folders[fi][page].slots[slot] = new
    }

    /// Clear a slot. If it linked a folder, that folder and its descendants are deleted.
    public mutating func clearSlot(folder id: UUID, page: PageIndex, slot: Int) throws {
        let fi = try checkSlot(id, page, slot)
        let old = folders[fi][page].slots[slot]
        folders[fi][page].slots[slot] = .empty
        if case .openFolder(let child) = old.action { removeFolderTree(child) }
    }

    /// Create a new folder linked from an empty slot. Returns the new folder's id.
    @discardableResult
    public mutating func createSubfolder(named name: String, in parent: UUID, page: PageIndex, slot: Int) throws -> UUID {
        let pi = try checkSlot(parent, page, slot)
        guard (depth(of: parent) ?? 0) < FolderPolicy.maxDepth else { throw ConfigEditError.folderDepthLimit }
        guard folders[pi][page].slots[slot].isEmpty else { throw ConfigEditError.slotOccupied }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ConfigEditError.emptyName }
        let folder = Folder(name: String(trimmed.prefix(ConfigValidator.maxFolderNameLength)), layout: .nested)
        folders.append(folder)
        folders[pi][page].slots[slot] = Slot(.openFolder(folder.id))
        return folder.id
    }

    /// First empty slot of a folder, in page order.
    public func firstEmptySlot(in id: UUID) -> (page: PageIndex, slot: Int)? {
        guard let f = folder(id) else { return nil }
        for page in layout(of: id).pages {
            if let s = f[page].slots.firstIndex(where: \.isEmpty) { return (page, s) }
        }
        return nil
    }

    public mutating func renameFolder(_ id: UUID, to name: String) throws {
        guard let fi = index(of: id) else { throw ConfigEditError.folderNotFound }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ConfigEditError.emptyName }
        folders[fi].name = String(trimmed.prefix(ConfigValidator.maxFolderNameLength))
    }

    /// Delete a folder, its descendants, and the slot linking to it.
    public mutating func deleteFolder(_ id: UUID) throws {
        guard id != rootFolderID else { throw ConfigEditError.cannotDeleteRoot }
        guard folder(id) != nil else { throw ConfigEditError.folderNotFound }
        for fi in folders.indices {
            for p in folders[fi].pages.indices {
                for s in folders[fi].pages[p].slots.indices where folders[fi].pages[p].slots[s].action == .openFolder(id) {
                    folders[fi].pages[p].slots[s] = .empty
                }
            }
        }
        removeFolderTree(id)
    }

    /// Move or swap two slots (action and style), possibly across pages and folders.
    /// Moving a folder link into one of its own descendants is rejected (would create a cycle).
    public mutating func moveSlot(from: SlotAddress, to: SlotAddress) throws {
        let fa = try checkSlot(from.folder, from.page, from.slot)
        let fb = try checkSlot(to.folder, to.page, to.slot)
        if from == to { return }
        let a = folders[fa][from.page].slots[from.slot]
        let b = folders[fb][to.page].slots[to.slot]
        try checkDepthMoving(a, to: to.folder)
        try checkDepthMoving(b, to: from.folder)
        var copy = self
        copy.folders[fa][from.page].slots[from.slot] = b
        copy.folders[fb][to.page].slots[to.slot] = a
        guard ConfigValidator.isValid(copy) else { throw ConfigEditError.invalidAction("move would break folder tree") }
        self = copy
    }

    /// Reject a move that would place a folder or any of its descendants past `FolderPolicy.maxDepth`.
    private func checkDepthMoving(_ slot: Slot, to destination: UUID) throws {
        guard let moved = slot.action.folderID, let destinationDepth = depth(of: destination) else { return }
        if destinationDepth + 1 + maxRelativeDepth(of: moved) > FolderPolicy.maxDepth {
            throw ConfigEditError.folderDepthLimit
        }
    }

    /// Distance from `id` to its deepest descendant; 0 for a leaf folder.
    private func maxRelativeDepth(of id: UUID) -> Int {
        guard let f = folder(id) else { return 0 }
        return f.childFolderIDs.map { 1 + maxRelativeDepth(of: $0) }.max() ?? 0
    }

    private mutating func removeFolderTree(_ id: UUID) {
        guard let f = folder(id) else { return }
        for child in f.childFolderIDs { removeFolderTree(child) }
        folders.removeAll { $0.id == id }
    }
}

public struct SlotAddress: Hashable, Codable, Sendable {
    public var folder: UUID
    public var page: PageIndex
    public var slot: Int
    public init(folder: UUID, page: PageIndex, slot: Int) {
        self.folder = folder; self.page = page; self.slot = slot
    }
}
