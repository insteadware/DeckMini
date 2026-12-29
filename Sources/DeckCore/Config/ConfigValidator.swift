import Foundation

public struct ConfigValidationIssue: Equatable, Sendable, CustomStringConvertible {
    public enum Kind: String, Sendable {
        case unsupportedVersion = "E_CFG_VERSION"
        case tooManyFolders = "E_CFG_FOLDER_COUNT"
        case missingRoot = "E_CFG_ROOT_MISSING"
        case duplicateFolderID = "E_CFG_DUP_FOLDER"
        case wrongPageCount = "E_CFG_PAGE_COUNT"
        case wrongSlotCount = "E_CFG_SLOT_COUNT"
        case invalidAction = "E_CFG_ACTION"
        case danglingFolderLink = "E_CFG_DANGLING_LINK"
        case folderLinkedTwice = "E_CFG_MULTI_PARENT"
        case rootLinked = "E_CFG_ROOT_LINKED"
        case orphanFolder = "E_CFG_ORPHAN"
        case cycle = "E_CFG_CYCLE"
        case selfLink = "E_CFG_SELF_LINK"
        case brightnessOutOfRange = "E_CFG_BRIGHTNESS"
        case doubleTapOutOfRange = "E_CFG_DOUBLE_TAP"
        case nameTooLong = "E_CFG_NAME"
        case invalidStyle = "E_CFG_STYLE"
    }

    public var kind: Kind
    public var folderID: UUID?
    public var detail: String

    public var code: String { kind.rawValue }
    public var description: String { "\(kind.rawValue): \(detail)" }
}

/// Validates a config before it is used or saved.
public enum ConfigValidator {
    public static let maxFolderNameLength = 64
    /// The editor can create at most 55 folders; older, deeper layouts stay far below this.
    /// Also bounds the recursion and tree walks below.
    public static let maxFolders = 500
    /// One visible character can carry unlimited combining marks, so text is capped in bytes too.
    static let maxTextBytes = 4096

    public static func validate(_ config: DeckConfig) -> [ConfigValidationIssue] {
        var issues: [ConfigValidationIssue] = []
        func add(_ k: ConfigValidationIssue.Kind, _ id: UUID?, _ d: String) {
            issues.append(.init(kind: k, folderID: id, detail: d))
        }

        guard config.folders.count <= maxFolders else {
            add(.tooManyFolders, nil, "\(config.folders.count) folders, at most \(maxFolders)")
            return issues
        }
        if config.version != DeckConfig.currentVersion {
            add(.unsupportedVersion, nil, "version \(config.version), expected \(DeckConfig.currentVersion)")
        }
        if !(0...100).contains(config.brightness) {
            add(.brightnessOutOfRange, nil, "brightness \(config.brightness)")
        }
        if !DeckConfig.doubleTapRange.contains(config.doubleTapMs) {
            add(.doubleTapOutOfRange, nil, "double-tap time \(config.doubleTapMs) ms")
        }

        var seen = Set<UUID>()
        for f in config.folders {
            if !seen.insert(f.id).inserted { add(.duplicateFolderID, f.id, "duplicate folder id") }
        }
        guard config.folder(config.rootFolderID) != nil else {
            add(.missingRoot, config.rootFolderID, "root folder not found")
            return issues
        }

        var parentCount: [UUID: Int] = [:]
        for f in config.folders {
            if f.name.count > maxFolderNameLength || f.name.utf8.count > maxTextBytes { add(.nameTooLong, f.id, "folder name too long") }
            let layout = config.layout(of: f.id)
            if f.pages.count != layout.pageCount {
                add(.wrongPageCount, f.id, "\(f.pages.count) pages, expected \(layout.pageCount)")
                continue
            }
            for (pi, page) in f.pages.enumerated() {
                if page.slots.count != layout.slotsPerPage {
                    add(.wrongSlotCount, f.id, "page \(pi + 1) has \(page.slots.count) slots, expected \(layout.slotsPerPage)")
                }
                for slot in page.slots {
                    let action = slot.action
                    if case .failure(let e) = StylePolicy.validate(slot.style) {
                        add(.invalidStyle, f.id, e.code)
                    }
                    for extra in [slot.double, slot.hold].compactMap({ $0 }) {
                        if case .failure(let e) = ActionValidator.validateExtra(extra) {
                            add(.invalidAction, f.id, "extra \(extra.typeName): \(e.code)")
                        }
                    }
                    if case .failure(let e) = ActionValidator.validateAppControl(slot) {
                        add(.invalidAction, f.id, "app control: \(e.code)")
                    }
                    if case .openFolder(let target) = action {
                        if target == f.id { add(.selfLink, f.id, "folder links to itself") }
                        if target == config.rootFolderID { add(.rootLinked, f.id, "root folder linked from a slot") }
                        if config.folder(target) == nil { add(.danglingFolderLink, f.id, "link to missing folder \(target)") }
                        parentCount[target, default: 0] += 1
                        continue
                    }
                    if case .failure(let e) = ActionValidator.validate(action, in: config) {
                        add(.invalidAction, f.id, "\(action.typeName): \(e.code)")
                    }
                }
            }
        }
        for (id, n) in parentCount where n > 1 {
            add(.folderLinkedTwice, id, "folder linked from \(n) slots")
        }

        // Reachability / cycle check via DFS from root.
        var visited = Set<UUID>()
        var onPath = Set<UUID>()
        func dfs(_ id: UUID) {
            if onPath.contains(id) { add(.cycle, id, "cycle detected"); return }
            guard visited.insert(id).inserted, let f = config.folder(id) else { return }
            onPath.insert(id)
            f.childFolderIDs.forEach(dfs)
            onPath.remove(id)
        }
        dfs(config.rootFolderID)
        for f in config.folders where !visited.contains(f.id) {
            add(.orphanFolder, f.id, "folder not reachable from root")
        }
        return issues
    }

    public static func isValid(_ config: DeckConfig) -> Bool { validate(config).isEmpty }
}
