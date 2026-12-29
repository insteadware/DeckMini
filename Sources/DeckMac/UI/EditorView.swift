import SwiftUI
import DeckCore
import DeckHID

/// Drag payloads (plain strings, in-app only).
enum DragPayload {
    static func slot(_ a: SlotAddress) -> String { "deckmini-slot:\(a.folder.uuidString):\(a.page.rawValue):\(a.slot)" }
    static func newKind(_ k: ActionKind) -> String { "deckmini-new:\(k.rawValue)" }

    enum Parsed { case slot(SlotAddress), newKind(ActionKind) }

    static func parse(_ s: String) -> Parsed? {
        let parts = s.split(separator: ":").map(String.init)
        if parts.count == 4, parts[0] == "deckmini-slot", let id = UUID(uuidString: parts[1]),
           let p = Int(parts[2]).flatMap(PageIndex.init(rawValue:)), let slot = Int(parts[3]) {
            return .slot(SlotAddress(folder: id, page: p, slot: slot))
        }
        if parts.count == 2, parts[0] == "deckmini-new", let k = ActionKind(rawValue: parts[1]), k != .empty { return .newKind(k) }
        return nil
    }
}

struct EditorView: View {
    @Environment(AppModel.self) private var model
    @State private var showInspector = true
    @State private var alertMessage: String?

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            FolderSidebar(alertMessage: $alertMessage)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240)
        } detail: {
            VStack(spacing: 0) {
                if let notice = model.configNotice {
                    NoticeBar(text: notice, symbol: "exclamationmark.triangle.fill") { model.configNotice = nil }
                }
                DeckCanvas(alertMessage: $alertMessage)
            }
            .inspector(isPresented: $showInspector) {
                InspectorView(alertMessage: $alertMessage)
                    .inspectorColumnWidth(min: 260, ideal: 300, max: 400)
            }
        }
        .toolbar {
            ToolbarItem(placement: .status) { DeviceStatusBadge() }
            ToolbarItem(placement: .primaryAction) {
                Button { showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.trailing") }
                    .help("Show or hide the inspector")
            }
        }
        .navigationTitle(model.editorFolder?.name ?? "DeckMini")
        .alert("DeckMini", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("OK") { alertMessage = nil }
        } message: { Text(alertMessage ?? "") }
    }
}

struct NoticeBar: View {
    let text: String
    let symbol: String
    let dismiss: () -> Void
    var body: some View {
        HStack {
            Image(systemName: symbol).foregroundStyle(.yellow)
            Text(text).font(.callout)
            Spacer()
            Button("Dismiss", action: dismiss)
        }
        .padding(10)
        .background(.yellow.opacity(0.12))
    }
}

struct DeviceStatusBadge: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.callout)
        }
        .padding(.horizontal, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
        .help(help)
    }

    private var color: Color {
        switch model.connection {
        case .connected: return .green
        case .error: return .red
        default: return .secondary
        }
    }

    private var text: String {
        switch model.connection {
        case .connected(let id): return id.model
        case .searching, .stopped: return "No device connected"
        case .error: return "Device error"
        }
    }

    private var help: String {
        switch model.connection {
        case .connected(let id):
            return "\(id.model)\(id.firmware.map { ", firmware \($0)" } ?? "")"
        case .searching, .stopped:
            return "Connect a Stream Deck Mini over USB. DeckMini checks every 2 seconds. You can still edit your layout."
        case .error(let c):
            return "HID error \(c). See Help › Collect Logs…"
        }
    }
}

// MARK: - Sidebar

struct FolderNode: Identifiable, Hashable {
    let id: UUID
    let name: String
    let children: [FolderNode]?

    static func tree(_ config: DeckConfig, _ id: UUID, depth: Int = 0) -> FolderNode? {
        guard let f = config.folder(id), depth < 64 else { return nil }
        let kids = f.childFolderIDs.compactMap { tree(config, $0, depth: depth + 1) }
        return FolderNode(id: f.id, name: f.name, children: kids.isEmpty ? nil : kids)
    }
}

struct FolderSidebar: View {
    @Environment(AppModel.self) private var model
    @Binding var alertMessage: String?
    @State private var renaming: UUID?
    @State private var renameText = ""

    var body: some View {
        let root = FolderNode.tree(model.config, model.config.rootFolderID)
        List(selection: Binding<UUID?>(get: { model.editorFolderID },
                                       set: { if let id = $0 { model.openInEditor(folder: id) } })) {
            Section("Folders") {
                if let root {
                    OutlineGroup([root], children: \.children) { node in
                        row(node)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Button {
                        if let e = model.createFolderInFirstEmptySlot(parent: model.editorFolderID) { alertMessage = e }
                    } label: {
                        Label(model.folderCreationLabel(in: model.editorFolderID),
                              systemImage: "folder.badge.plus")
                    }
                    .disabled(!model.canCreateSubfolder(in: model.editorFolderID))
                    .help(model.canCreateSubfolder(in: model.editorFolderID)
                          ? "Create a folder in the first empty slot of the current folder"
                          : "Subfolders are the deepest level (Home → Folder → Subfolder).")
                    Spacer()
                }
                Text("Home → Folder → Subfolder (2 levels max)")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
        .sheet(item: Binding(get: { renaming.map { RenameTarget(id: $0) } }, set: { renaming = $0?.id })) { target in
            RenameSheet(name: $renameText) {
                if let e = model.renameFolder(target.id, to: renameText) { alertMessage = e }
                renaming = nil
            } cancel: { renaming = nil }
        }
    }

    private func row(_ node: FolderNode) -> some View {
        let isRoot = node.id == model.config.rootFolderID
        let term = model.folderTerm(for: node.id)
        return Label(node.name, systemImage: isRoot ? "house" : "folder")
            .tag(node.id)
            .accessibilityLabel(isRoot ? "\(node.name), Home" : "\(node.name), \(term)")
            .contextMenu {
                Button("Rename…") { renameText = node.name; renaming = node.id }
                Button(model.folderCreationLabel(in: node.id)) {
                    if let e = model.createFolderInFirstEmptySlot(parent: node.id) { alertMessage = e }
                }
                .disabled(!model.canCreateSubfolder(in: node.id))
                if !isRoot {
                    Divider()
                    Button("Delete Folder", role: .destructive) { confirmDelete(node) }
                }
            }
    }

    private func confirmDelete(_ node: FolderNode) {
        let alert = NSAlert()
        alert.messageText = "Delete “\(node.name)”?"
        alert.informativeText = "The folder, its actions and any folders inside it will be deleted. This can’t be undone."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn, let e = model.deleteFolder(node.id) { alertMessage = e }
    }
}

struct RenameTarget: Identifiable { let id: UUID }

struct RenameSheet: View {
    @Binding var name: String
    let save: () -> Void
    let cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename Folder").font(.headline)
            TextField("Name", text: $name).frame(width: 260).onSubmit(save)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button("Rename", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }
}
