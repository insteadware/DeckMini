import SwiftUI
import DeckCore
import DeckHID

/// Center pane: 3×2 deck preview for the folder/page being edited.
struct DeckCanvas: View {
    @Environment(AppModel.self) private var model
    @Binding var alertMessage: String?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 20) {
            breadcrumb

            if model.editorLayout == .nested {
                Picker("Page", selection: $model.editorPage) {
                    Text("Page 1").tag(PageIndex.first)
                    Text("Page 2").tag(PageIndex.second)
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                .accessibilityLabel("Page")
            } else {
                Text("Home has six keys. Back and Down/Up appear inside folders.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(height: 24)
            }

            Grid(horizontalSpacing: 14, verticalSpacing: 14) {
                GridRow { key(0); key(1); key(2) }
                GridRow { key(3); key(4); key(5) }
            }
            .padding(22)
            .background(RoundedRectangle(cornerRadius: 22).fill(Color(white: 0.12)))
            .shadow(radius: 6, y: 2)

            ActionPalette()

            bottomBar
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var breadcrumb: some View {
        HStack(spacing: 4) {
            let path = model.config.path(to: model.editorFolderID) ?? [model.config.rootFolderID]
            ForEach(Array(path.enumerated()), id: \.offset) { i, id in
                if i > 0 { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                Button(model.config.folder(id)?.name ?? "?") { model.openInEditor(folder: id) }
                    .buttonStyle(.link)
                    .disabled(id == model.editorFolderID)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Folder path")
    }

    private var bottomBar: some View {
        @Bindable var model = model
        return HStack(spacing: 18) {
            Toggle("Show this page on the deck", isOn: $model.mirrorEditorOnDeck)
                .help("When on, the connected Stream Deck follows the folder and page you are editing.")
            HStack {
                Image(systemName: "sun.min")
                Slider(value: Binding(get: { Double(model.brightness) }, set: { model.setBrightness(Int($0)) }),
                       in: 0...100, step: 5, onEditingChanged: { editing in
                           if editing { model.beginBrightness() } else { model.finishBrightness() }
                       })
                    .onDisappear { model.finishBrightness() }
                    .frame(width: 140)
                    .accessibilityLabel("Key brightness")
                Image(systemName: "sun.max")
            }
            .help("Key brightness (applied when a device is connected)")
            .disabled(!model.connection.isConnected)
        }
        .font(.callout)
    }

    @ViewBuilder
    private func key(_ key: Int) -> some View {
        let face = editorFace(key)
        let appearance = KeyPresentation.appearance(for: face, config: model.config, micStatus: model.micStatus, icons: model.icons)
        switch model.editorLayout.role(ofKey: key)! {
        case .back:
            NavKeyTile(appearance: appearance, alertMessage: $alertMessage,
                       springAction: { goBackInEditor() },
                       dropTarget: { model.config.parent(of: model.editorFolderID).map { ($0.id, nil) } })
                .onTapGesture { goBackInEditor() }
                .accessibilityAction { goBackInEditor() }
                .accessibilityLabel("Back to \(appearance.title)")
                .accessibilityAddTraits(.isButton)
                .help("Back — fixed navigation key. While dragging a key, hold it here to go up a folder, or drop it here to move it to the parent folder.")
        case .pageToggle:
            NavKeyTile(appearance: appearance, alertMessage: $alertMessage,
                       springAction: { model.editorPage = model.editorPage.toggled },
                       dropTarget: { (model.editorFolderID, model.editorPage.toggled) })
                .onTapGesture { model.editorPage = model.editorPage.toggled }
                .accessibilityAction { model.editorPage = model.editorPage.toggled }
                .accessibilityLabel(model.editorPage == .first ? "Down, go to page 2" : "Up, go to page 1")
                .accessibilityAddTraits(.isButton)
                .help("Page toggle — fixed navigation key. While dragging a key, hold it here to switch pages, or drop it here to move it to the other page.")
        case .slot(let slot):
            SlotTile(slot: slot, appearance: appearance, alertMessage: $alertMessage)
        }
    }

    private func editorFace(_ key: Int) -> KeyFace {
        switch model.editorLayout.role(ofKey: key)! {
        case .back:
            return .back(parentName: model.config.parent(of: model.editorFolderID)?.name)
        case .pageToggle:
            return model.editorPage == .first ? .pageDown : .pageUp
        case .slot(let slot):
            return .slot(model.editorFolder?.slot(page: model.editorPage, slot: slot) ?? .empty, slot: slot)
        }
    }

    private func goBackInEditor() {
        guard let parent = model.config.parent(of: model.editorFolderID) else { return }
        let child = model.editorFolderID
        model.openInEditor(folder: parent.id)
        if let addr = model.linkAddress(of: child) { model.editorPage = addr.page; model.selectedSlot = addr.slot }
    }
}

struct KeyTile: View {
    let appearance: KeyAppearance
    let selected: Bool
    var fixed = false
    var hasExtras = false
    var dropTargeted = false

    var body: some View {
        Image(nsImage: KeyRenderer.nsImage(appearance, pixels: 192))
            .resizable()
            .interpolation(.high)
            .frame(width: 96, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? Color.accentColor : (dropTargeted ? Color.accentColor.opacity(0.6) : Color.white.opacity(0.08)),
                                  lineWidth: selected || dropTargeted ? 3 : 1))
            .overlay(alignment: .topTrailing) {
                if fixed || hasExtras {
                    Image(systemName: fixed ? "lock.fill" : "hand.tap.fill")
                        .font(.system(size: 9)).foregroundStyle(.white.opacity(0.5)).padding(6)
                }
            }
            .contentShape(Rectangle())
    }
}

struct SlotTile: View {
    @Environment(AppModel.self) private var model
    let slot: Int
    let appearance: KeyAppearance
    @Binding var alertMessage: String?
    @State private var targeted = false
    @State private var spring = SpringLoader()

    var body: some View {
        let action = model.editorFolder?.action(page: model.editorPage, slot: slot) ?? .empty
        let extras = model.editorFolder?.slot(page: model.editorPage, slot: slot).extraDescriptions ?? []
        let address = SlotAddress(folder: model.editorFolderID, page: model.editorPage, slot: slot)
        KeyTile(appearance: appearance, selected: model.selectedSlot == slot, hasExtras: !extras.isEmpty, dropTargeted: targeted)
            // One single-tap handler: select immediately, and treat the second click of a
            // double-click as "open folder". (A separate count: 2 gesture would make SwiftUI
            // delay every single click by the system double-click interval.)
            .onTapGesture {
                select()
                if NSApp.currentEvent?.clickCount ?? 1 >= 2, case .openFolder(let id) = action {
                    model.openInEditor(folder: id)
                }
            }
            // `onDrag` builds the payload when the drag *starts*. (`.draggable` evaluates it lazily
            // at drop time; by then a spring-loaded page/folder switch has changed what this tile
            // shows, and the wrong key would be moved.)
            .onDrag {
                NSItemProvider(object: DragPayload.slot(address) as NSString)
            } preview: {
                KeyTile(appearance: appearance, selected: false).opacity(0.8)
            }
            .deckDrop { raw in
                guard let parsed = DragPayload.parse(raw) else { return }
                handleDrop(parsed, onto: address)
            } onHover: { isOver in
                targeted = isOver
                // Hovering a dragged key over a folder key opens that folder (like Finder).
                spring.cancel()
                if isOver, case .openFolder(let id) = action {
                    spring.schedule { model.openInEditor(folder: id) }
                }
            }
            .accessibilityElement()
            .accessibilityLabel(([accessibilityText(action)] + extras).joined(separator: ". "))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { select() }
            .accessibilityAction(named: "Open Folder") {
                if case .openFolder(let id) = action { model.openInEditor(folder: id) }
            }
            .help(action.isEmpty ? "Empty slot — drag an action here" : appearance.title)
    }

    private func select() {
        model.selectedSlot = slot
        model.pendingKind = nil
    }

    private func accessibilityText(_ action: Action) -> String {
        let pos = "Slot \(slot + 1)"
        switch action {
        case .empty: return "\(pos), empty"
        case .openFolder: return "\(pos), folder \(appearance.title). Double-click to open."
        default: return "\(pos), \(ActionKind(action).label): \(appearance.title)"
        }
    }

    private func handleDrop(_ parsed: DragPayload.Parsed, onto address: SlotAddress) {
        model.selectedSlot = address.slot
        switch parsed {
        case .slot(let from):
            if let e = model.moveSlot(from: from, to: address) { alertMessage = e }
        case .newKind(let kind):
            let current = model.config.folder(address.folder)?.action(page: address.page, slot: address.slot) ?? .empty
            if !current.isEmpty {
                alertMessage = "That slot is in use. Clear it first or drop onto an empty slot."
                return
            }
            switch kind {
            case .empty, .minimize, .quit: break // never produced by a drag
            case .microphone: if let e = model.setSelectedAction(.toggleMicrophoneMute) { alertMessage = e }
            case .folder: if let e = model.createFolder(in: address.folder, page: address.page, slot: address.slot) { alertMessage = e }
            case .url, .browserProfile: model.pendingKind = kind
            case .application:
                if let app = MacActionPerformer.chooseApplication(),
                   let e = model.setSelectedAction(.openApplication(bundleIdentifier: app.bundleIdentifier, path: app.path)) {
                    alertMessage = e
                }
            }
        }
    }
}

/// Draggable action types.
struct ActionPalette: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let hint = Text("Drag onto a slot:").font(.callout).foregroundStyle(.secondary).fixedSize()
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                hint
                items([.url, .application, .browserProfile, .microphone, .folder])
            }
            VStack(spacing: 8) {
                hint
                HStack(spacing: 10) { items([.url, .application, .browserProfile]) }
                HStack(spacing: 10) { items([.microphone, .folder]) }
            }
        }
    }

    private func items(_ kinds: [ActionKind]) -> some View {
        ForEach(kinds) { paletteItem($0) }
    }

    @ViewBuilder
    private func paletteItem(_ kind: ActionKind) -> some View {
        let title = kind == .folder
            ? model.folderCreationLabel(in: model.editorFolderID)
            : kind.label
        let blocked = kind == .folder && !model.canCreateSubfolder(in: model.editorFolderID)
        if blocked {
            chip(title, kind: kind)
                .opacity(0.45)
                .help("Subfolders are the deepest level (Home → Folder → Subfolder).")
                .accessibilityLabel("\(title), unavailable")
        } else {
            chip(title, kind: kind)
                .draggable(DragPayload.newKind(kind))
                .accessibilityLabel("\(title), draggable")
                .accessibilityHint("Drag onto an empty slot, or select a slot and choose the type in the inspector")
        }
    }

    private func chip(_ title: String, kind: ActionKind) -> some View {
        Label(title, systemImage: kind.symbol)
            .font(.callout)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(Color.secondary.opacity(0.15)))
    }
}

/// Runs an action after a dragged item has hovered over a target for a moment
/// (macOS "spring-loading"). Cancelled when the item leaves or is dropped.
@MainActor
final class SpringLoader {
    static let delay: Duration = .milliseconds(700)
    private var task: Task<Void, Never>?

    func schedule(_ action: @escaping @MainActor () -> Void) {
        task?.cancel()
        task = Task { @MainActor in
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled else { return }
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            action()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

/// Back and Down/Up keys. While a key is being dragged:
/// - hovering triggers `springAction` (go up a folder / switch page) after a short delay;
/// - dropping moves the dragged key into the first empty slot of `dropTarget`
///   (folder, and optionally a specific page).
struct NavKeyTile: View {
    @Environment(AppModel.self) private var model
    let appearance: KeyAppearance
    @Binding var alertMessage: String?
    let springAction: @MainActor () -> Void
    let dropTarget: @MainActor () -> (UUID, PageIndex?)?
    @State private var targeted = false
    @State private var spring = SpringLoader()

    var body: some View {
        KeyTile(appearance: appearance, selected: false, fixed: true, dropTargeted: targeted)
            .deckDrop { raw in
                spring.cancel()
                guard case .slot(let from)? = DragPayload.parse(raw), let (folder, page) = dropTarget() else { return }
                if let e = model.moveToFirstEmptySlot(from: from, folder: folder, page: page) { alertMessage = e }
            } onHover: { isOver in
                targeted = isOver
                if isOver { spring.schedule(springAction) } else { spring.cancel() }
            }
    }
}

// MARK: - Drop handling

/// Wraps a main-actor closure so it can be carried through NSItemProvider's background callback.
/// It is only ever *called* on the main actor (see `DeckDropModifier`).
private struct MainActorBox<T>: @unchecked Sendable { let value: T }

/// Accepts DeckMini's in-app drag payloads (plain text), from both key drags (`onDrag`, which
/// builds the payload at drag start) and the action palette (`.draggable`).
private struct DeckDropModifier: ViewModifier {
    let perform: @MainActor (String) -> Void
    let onHover: @MainActor (Bool) -> Void
    @Environment(AppModel.self) private var model
    @State private var over = false

    func body(content: Content) -> some View {
        content
            .onDrop(of: [.utf8PlainText, .plainText], isTargeted: $over) { providers in
                let types = providers.flatMap(\.registeredTypeIdentifiers).joined(separator: ",")
                guard let provider = providers.first, provider.canLoadObject(ofClass: NSString.self) else {
                    model.logger.log(.warning, .config, "editor_drop", ["result": "rejected", "types": .string(types)])
                    return false
                }
                let box = MainActorBox(value: perform)
                let logger = model.logger
                _ = provider.loadObject(ofClass: NSString.self) { object, error in
                    guard let text = (object as? NSString).map({ String($0) }) else {
                        logger.log(.warning, .config, "editor_drop", ["result": "unreadable", "types": .string(types)])
                        return
                    }
                    // Not DispatchQueue.main: the drop may open a file picker, and while a block on that
                    // queue is waiting nothing else on it runs, so the deck would stop responding.
                    RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { box.value(text) } }
                }
                return true
            }
            .onChange(of: over) { _, isOver in onHover(isOver) }
    }
}

extension View {
    func deckDrop(perform: @escaping @MainActor (String) -> Void, onHover: @escaping @MainActor (Bool) -> Void) -> some View {
        modifier(DeckDropModifier(perform: perform, onHover: onHover))
    }
}
