import SwiftUI
import DeckCore
import DeckHID

/// Right pane: edit the selected slot.
struct InspectorView: View {
    @Environment(AppModel.self) private var model
    @Binding var alertMessage: String?

    var body: some View {
        Form {
            if let slot = model.selectedSlot {
                let trigger = model.activeTrigger
                SlotInspector(slot: slot, trigger: trigger,
                              action: model.selectedKey?[trigger] ?? .empty, alertMessage: $alertMessage)
                    .id("\(model.editorFolderID)-\(model.editorPage.rawValue)-\(slot)-\(trigger)")
            } else {
                Section {
                    Text("Select a key to edit it.")
                        .foregroundStyle(.secondary)
                    Text(model.editorLayout == .home
                         ? "Home has six keys and no navigation buttons. Inside a folder, top-left is Back and bottom-left switches between Page 1 and Page 2."
                         : "Top-left is Back and bottom-left switches between Page 1 and Page 2. Each folder has two pages of four keys.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section("Hardware") {
                    Text(StreamDeckMiniProtocol.verifiedOnHardware
                         ? "Stream Deck Mini protocol verified."
                         : "Tested on a real Stream Deck Mini: keys, folders, custom icons, tap, double tap, hold and microphone mute.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct SlotInspector: View {
    @Environment(AppModel.self) private var model
    let slot: Int
    let trigger: KeyTrigger
    /// The key's action for `trigger`.
    let action: Action
    @Binding var alertMessage: String?
    @State private var urlText = ""
    @State private var urlError: String?
    @State private var folderName = ""
    @State private var pendingBrowser: AppRef?
    @FocusState private var nameFocused: Bool

    private var kind: ActionKind { model.pendingKind ?? ActionKind(action) }

    /// Folder actions create a new Folder on Home or a new Subfolder inside a Folder.
    private func actionLabel(_ k: ActionKind) -> String {
        if k == .empty, trigger != .tap { return "None" }
        return k == .folder ? model.folderCreationLabel(in: model.editorFolderID) : k.label
    }

    /// Which kind of press opens the app that Minimize and Quit act on.
    private var openerTrigger: KeyTrigger {
        KeyTrigger.allCases.first { model.selectedKey?[$0]?.opensApp == true } ?? .tap
    }

    /// The browser profile this key opens, if any.
    private var openedProfile: AppRef? {
        switch model.selectedKey?.opener {
        case .openURL(_, let browser)?: return browser?.profileDirectory == nil ? nil : browser
        case .openApplication(let bid, let path, let profile?)?: return AppRef(bundleIdentifier: bid, path: path, profileDirectory: profile)
        default: return nil
        }
    }

    private var minimizeNote: String {
        guard let ref = openedProfile, let profile = ref.profileDirectory else {
            return "This hides all of the app’s windows, like ⌘H. For a link, that is the whole browser, not just one tab. Nothing happens if the app isn’t open."
        }
        if ProfiledBrowsers.process(for: profile, bundleIdentifier: ref.bundleIdentifier) != .shared {
            return "This hides only this profile’s windows, like ⌘H."
        }
        return needsHelper
            ? "This browser runs all its profiles as one app, so all of them are hidden. To minimize only this one, add DeckMini Helper to it."
            : "This minimizes only this profile’s windows into the Dock, like ⌘M."
    }

    private var needsHelper: Bool {
        guard let ref = openedProfile, let profile = ref.profileDirectory,
              ProfiledBrowsers.process(for: profile, bundleIdentifier: ref.bundleIdentifier) == .shared else { return false }
        return !ChromiumHelper.isInstalled(profile: profile, bundleIdentifier: ref.bundleIdentifier)
    }

    @ViewBuilder
    private var helperButton: some View {
        if needsHelper, let ref = openedProfile {
            Button("Set Up Helper…") {
                model.setUpChromiumHelper(profileName: BrowserProfiles.name(ref.profileDirectory, bundleIdentifier: ref.bundleIdentifier) ?? "this profile")
            }
        }
    }

    private var quitNote: String {
        let scope: String
        if let ref = openedProfile, let profile = ref.profileDirectory {
            scope = ProfiledBrowsers.process(for: profile, bundleIdentifier: ref.bundleIdentifier) == .shared
                ? (needsHelper
                    ? "This browser runs all its profiles as one app, so the others quit too. To close only this one, add DeckMini Helper to it."
                    : "Only this profile’s windows close.")
                : "Only this profile quits."
        } else {
            scope = "For a link, the whole browser quits with all its tabs."
        }
        return "Apps can still ask about unsaved work. \(scope) Nothing happens if the app isn’t open."
    }

    private var timingNote: String? {
        switch trigger {
        case .double: return "Runs when you tap the key twice. Change how quickly in DeckMini › Settings."
        case .hold: return "Runs after the key is held for half a second."
        case .tap: return nil
        }
    }

    private var kinds: [ActionKind] {
        ActionKind.allCases.filter {
            switch $0 {
            case .folder: return trigger == .tap
            case .minimize, .quit: return model.selectedKey?.opener != nil
            default: return true
            }
        }
    }

    /// Actions that can be run from the editor (folders open with a double-click instead).
    private var canTry: Bool {
        guard model.pendingKind == nil else { return false }
        switch action {
        case .openURL, .openApplication, .toggleMicrophoneMute, .minimize, .quit: return true
        case .openFolder, .empty: return false
        }
    }

    private var heading: String {
        model.editorLayout == .home ? "Key \(slot + 1)" : "Slot \(slot + 1) · \(model.editorPage.displayName)"
    }

    var body: some View {
        Section(heading) {
            if model.selectedAction?.isEmpty == false {
                Picker("When you", selection: Binding(get: { trigger }, set: { model.editingTrigger = $0 })) {
                    ForEach(KeyTrigger.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Picker("Action", selection: Binding(get: { kind }, set: { choose($0) })) {
                ForEach(kinds) { k in
                    Label(actionLabel(k), systemImage: k.symbol).tag(k)
                }
            }
            if canTry {
                Button {
                    model.perform(action, slot: slot, opener: model.selectedKey?.opener, trigger: trigger, showFailure: true)
                } label: { Label("Try It", systemImage: "play.fill") }
                .help("Run this key's action now, as if it were pressed on the deck")
            }
            if let note = timingNote { Text(note).font(.caption).foregroundStyle(.secondary) }
            if kind == .folder, !model.canCreateSubfolder(in: model.editorFolderID) {
                Text("Subfolders are the deepest level (Home → Folder → Subfolder). This subfolder can hold actions but no more folders.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: loadFields)
        .onChange(of: action) { _, _ in loadFields() }

        switch kind {
        case .empty:
            EmptyView()
        case .url:
            urlSection
        case .application:
            Section("Application") {
                if case .openApplication(let bid, let path, let profile) = action,
                   let resolved = AppResolver.resolve(bundleIdentifier: bid, path: path) {
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: resolved.url.path)).resizable().frame(width: 32, height: 32)
                        VStack(alignment: .leading) {
                            Text(resolved.name)
                            Text(bid ?? resolved.url.path).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    let profiles = BrowserProfiles.list(bundleIdentifier: bid)
                    if !profiles.isEmpty {
                        Picker("Profile", selection: Binding<String?>(get: { profile }, set: { dir in
                            if let e = model.setSelectedAction(.openApplication(bundleIdentifier: bid, path: path, profile: dir)) { alertMessage = e }
                        })) {
                            Text("Last used").tag(String?.none)
                            ForEach(profiles) { p in Text(p.name).tag(String?.some(p.directory)) }
                            if let profile, !profiles.contains(where: { $0.directory == profile }) {
                                Text("Missing profile").tag(String?.some(profile))
                            }
                        }
                        if let profile, !profiles.contains(where: { $0.directory == profile }) {
                            Label("This profile no longer exists in \(resolved.name). The key will open the last-used profile.",
                                  systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                        }
                    }
                } else if case .openApplication(let bid, let path, _) = action {
                    Label("Not found: \(bid ?? path ?? "?")", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Button("Choose Application…", action: chooseApp)
            }
        case .browserProfile:
            browserProfileSection
        case .minimize:
            Section("Minimize / Show") {
                Text("Minimizes the app that \(openerTrigger.label) opens. Do it again to bring the app back.")
                Text(minimizeNote).font(.caption).foregroundStyle(.secondary)
                helperButton
            }
        case .quit:
            Section("Quit App") {
                Text("Quits the app that \(openerTrigger.label) opens, like ⌘Q.")
                Text(quitNote)
                    .font(.caption).foregroundStyle(.secondary)
                helperButton
            }
        case .microphone:
            Section("Toggle microphone mute") {
                Label(MicStatusText.describe(model.micStatus), systemImage: model.micStatus.isMuted ? "mic.slash" : "mic")
                Text(MicStatusText.detail(model.micStatus, target: model.micTarget)).font(.caption).foregroundStyle(.secondary)
                Picker("Microphone", selection: Binding(get: { model.micTarget }, set: { model.setMicTarget($0) })) {
                    Text("Mac’s current input").tag(MicTarget.systemDefault)
                    Text("All microphones").tag(MicTarget.all)
                    Divider()
                    ForEach(micChoices, id: \.self) { choice in
                        if case .device(_, let name) = choice { Text(name).tag(choice) }
                    }
                }
                .disabled(model.micStatus.isMuted)
                if model.micStatus.isMuted {
                    Text("Unmute to choose another microphone.").font(.caption).foregroundStyle(.secondary)
                }
                if model.micTarget == .all, !model.unmutableMics.isEmpty {
                    Label("Can’t be muted: \(model.unmutableMics.joined(separator: ", "))", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text("Applies to every microphone key. Apps using a microphone that isn’t chosen here are not affected. DeckMini never records audio and does not need microphone permission.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .folder:
            folderSection
        }

        if trigger == .tap, !action.isEmpty {
            AppearanceSection(address: SlotAddress(folder: model.editorFolderID, page: model.editorPage, slot: slot),
                              action: model.selectedKey?.faceAction ?? action, alertMessage: $alertMessage)
            Section {
                Button("Clear Key", role: .destructive) { clear() }
            } footer: {
                if case .openFolder = action {
                    Text("Clearing a folder key deletes the folder and everything inside it.").font(.caption)
                }
            }
        }
    }

    // MARK: URL

    private var currentBrowser: AppRef? {
        if case .openURL(_, let b) = action { return b }
        return pendingBrowser
    }

    private var urlSection: some View {
        Section("Web address") {
            TextField("Web address", text: $urlText, prompt: Text("https://youtube.com"))
                .labelsHidden()
                .onSubmit(applyURL)
            if let urlError { Text(urlError).font(.caption).foregroundStyle(.red) }
            let current = currentBrowser
            let browsers = MacActionPerformer.installedBrowsers(current: current)
            // Match the saved browser ignoring its profile (shown in its own row below).
            let match = current.flatMap { cur -> AppRef? in
                var noProfile = cur; noProfile.profileDirectory = nil
                return browsers.first { $0.ref.sameTarget(as: noProfile) }?.ref
            }
            Picker("Open with", selection: Binding<AppRef?>(get: { match ?? current }, set: { setBrowser($0) })) {
                Text("Default browser").tag(AppRef?.none)
                ForEach(browsers, id: \.ref) { b in Text(b.name).tag(AppRef?.some(b.ref)) }
                if let current, match == nil { Text("Missing browser").tag(AppRef?.some(current)) }
            }
            if let current {
                let profiles = BrowserProfiles.list(bundleIdentifier: current.bundleIdentifier)
                let missing = current.profileDirectory.map { dir in !profiles.contains { $0.directory == dir } } ?? false
                if !profiles.isEmpty || missing {
                    Picker("Profile", selection: Binding<String?>(get: { current.profileDirectory }, set: { dir in
                        var b = match ?? current
                        b.profileDirectory = dir
                        setBrowser(b)
                    })) {
                        Text("Last used").tag(String?.none)
                        ForEach(profiles) { p in Text(p.name).tag(String?.some(p.directory)) }
                        if missing, let dir = current.profileDirectory { Text("Missing profile").tag(String?.some(dir)) }
                    }
                    if missing {
                        Label("That profile no longer exists; the link will open in the browser's last-used profile.",
                              systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            if current?.bundleIdentifier == "com.apple.Safari" {
                Text("To use a Safari profile: open this site in Safari, then choose Safari › Settings › Websites › Open Links With Profile and pick the profile for it. Safari will use it for this key.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Only http, https and mailto links are allowed. The browser does any downloading; DeckMini itself does not connect to the internet.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Apply", action: applyURL).keyboardShortcut(.defaultAction)
        }
    }

    private func setBrowser(_ b: AppRef?) {
        if case .openURL(let url, _) = action {
            if let e = model.setSelectedAction(.openURL(url, browser: b)) { alertMessage = e }
        } else {
            pendingBrowser = b
        }
    }

    // MARK: Browser profile

    /// Connected microphones, plus the chosen one if it is disconnected so the picker can show it.
    private var micChoices: [MicTarget] {
        var choices = model.microphones.map { mic -> MicTarget in
            // Same device under a new name: keep the stored choice so the picker finds its selection.
            if case .device(mic.uid, _) = model.micTarget { return model.micTarget }
            return .device(uid: mic.uid, name: mic.name)
        }
        if case .device = model.micTarget, !choices.contains(model.micTarget) { choices.append(model.micTarget) }
        return choices
    }

    /// One menu of every installed browser's profiles. Choosing one makes a key that opens that
    /// browser in that profile (stored as an Open Application action with a profile).
    private var browserProfileSection: some View {
        Section("Browser profile") {
            let browsers = BrowserProfiles.installed(current: currentProfile)
            let choices = browsers.flatMap { b in
                b.profiles.map { AppRef(bundleIdentifier: b.app.bundleIdentifier, path: b.app.path, profileDirectory: $0.directory) }
            }
            // Match the saved key by browser and profile; its stored app path may differ.
            let match = currentProfile.flatMap { cur in choices.first { $0.sameTarget(as: cur) } }
            if !choices.isEmpty || currentProfile != nil {
                Picker("Open", selection: Binding<AppRef?>(get: { match ?? currentProfile }, set: { setProfile($0) })) {
                    if currentProfile == nil { Text("Choose a profile…").tag(AppRef?.none) }
                    ForEach(browsers, id: \.app) { b in
                        Section(b.name) {
                            ForEach(b.profiles) { p in
                                Text("\(b.name) – \(p.name)")
                                    .tag(AppRef?.some(AppRef(bundleIdentifier: b.app.bundleIdentifier, path: b.app.path, profileDirectory: p.directory)))
                            }
                        }
                    }
                    if let currentProfile, match == nil { Text("Missing profile").tag(AppRef?.some(currentProfile)) }
                }
            }
            if currentProfile != nil, match == nil {
                Label("That browser or profile wasn't found on this Mac. If the browser is installed, the key opens it normally.",
                      systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            } else if choices.isEmpty {
                Text("No browser profiles found. Install Chrome, Brave, Edge, Chromium or Waterfox and open it once.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text("Safari can't open a profile on request. Use an Open URL key instead, and in Safari set that site under Settings › Websites › Open Links With Profile.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var currentProfile: AppRef? {
        guard case .openApplication(let bid, let path, let profile?) = action else { return nil }
        return AppRef(bundleIdentifier: bid, path: path, profileDirectory: profile)
    }

    private func setProfile(_ ref: AppRef?) {
        guard let ref else { return }
        if let e = model.setSelectedAction(.openApplication(bundleIdentifier: ref.bundleIdentifier, path: ref.path,
                                                            profile: ref.profileDirectory)) { alertMessage = e }
    }

    // MARK: Folder

    @ViewBuilder
    private var folderSection: some View {
        if case .openFolder(let id) = action, let folder = model.config.folder(id) {
            Section(model.folderTerm(for: id)) {
                LabeledContent("Name") {
                    TextField("Name", text: $folderName)
                        .labelsHidden()
                        .focused($nameFocused)
                        .onSubmit { rename(id) }
                        .onChange(of: nameFocused) { _, focused in if !focused { rename(id) } }
                }
                Button("Open \(model.folderTerm(for: id))") { model.openInEditor(folder: id) }
                Text("\(folder.usedSlotCount) of \(model.config.layout(of: id).capacity) keys used. Double-click the key to open it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Actions

    private func loadFields() {
        switch action {
        case .openURL(let url, _): urlText = url.absoluteString
        case .openFolder(let id): folderName = model.config.folder(id)?.name ?? ""
        default: break
        }
    }

    private func choose(_ k: ActionKind) {
        guard k != ActionKind(action) || model.pendingKind != nil else { return }
        if !action.isEmpty, k != ActionKind(action), case .openFolder = action {
            alertMessage = "This key holds a folder. Use “Clear Key” first (this deletes the folder)."
            return
        }
        switch k {
        case .empty: clear()
        case .microphone: if let e = model.setSelectedAction(.toggleMicrophoneMute) { alertMessage = e }
        case .minimize: if let e = model.setSelectedAppControl(.minimize) { alertMessage = e }
        case .quit: if let e = model.setSelectedAppControl(.quit) { alertMessage = e }
        case .application: model.pendingKind = .application; chooseApp()
        case .browserProfile:
            // The current action stays until a profile is picked.
            model.pendingKind = ActionKind(action) == .browserProfile ? nil : .browserProfile
        case .folder:
            createFolderHere()
        case .url:
            // The current action stays until an address is applied.
            model.pendingKind = k
        }
    }

    private func applyURL() {
        switch URLPolicy.parse(urlText) {
        case .success(let url):
            urlError = nil
            if let e = model.setSelectedAction(.openURL(url, browser: currentBrowser)) { urlError = e } else { urlText = url.absoluteString }
        case .failure(let e):
            urlError = e.description
        }
    }

    private func chooseApp() {
        guard let app = MacActionPerformer.chooseApplication() else { return }
        if let e = model.setSelectedAction(.openApplication(bundleIdentifier: app.bundleIdentifier, path: app.path)) { alertMessage = e }
    }

    private func rename(_ id: UUID) {
        guard folderName != model.config.folder(id)?.name else { return }
        if let e = model.renameFolder(id, to: folderName) { alertMessage = e }
    }

    /// Choosing the Folder/Subfolder action creates it immediately, then puts the cursor in its name.
    private func createFolderHere() {
        // Check first: the key's current action is replaced only if a folder can go here.
        guard model.canCreateSubfolder(in: model.editorFolderID) else {
            alertMessage = AppModel.describe(.folderDepthLimit)
            return
        }
        let old = model.selectedKey
        if !action.isEmpty { model.clearSelected() }
        if let e = model.createFolder(in: model.editorFolderID, page: model.editorPage, slot: slot) {
            alertMessage = e
            return
        }
        if let old, let e = model.copyExtras(from: old) { alertMessage = e }
        model.pendingKind = nil
        DispatchQueue.main.async {
            nameFocused = true
            DispatchQueue.main.async { NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: nil) }
        }
    }

    private func clear() {
        if trigger != .tap {
            if let e = model.setSelectedExtra(nil) { alertMessage = e }
            return
        }
        if case .openFolder(let id) = action {
            let alert = NSAlert()
            alert.messageText = "Delete folder “\(model.config.folder(id)?.name ?? "")”?"
            alert.informativeText = "Clearing this key deletes the folder and all actions and folders inside it."
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        model.clearSelected()
    }
}

/// Label, icon and background colour for the selected key.
struct AppearanceSection: View {
    @Environment(AppModel.self) private var model
    /// The key this section edits, captured once when the view is created. The parent re-renders
    /// with the *new* selection before this view goes away, so a plain `let` would make the
    /// click-away save land on the wrong key.
    @State private var address: SlotAddress
    let action: Action
    @Binding var alertMessage: String?

    init(address: SlotAddress, action: Action, alertMessage: Binding<String?>) {
        _address = State(initialValue: address)
        self.action = action
        _alertMessage = alertMessage
    }
    @State private var titleText = ""
    /// Set only when the user types, so a view going away never writes an untouched field.
    @State private var titleEdited = false
    @FocusState private var titleFocused: Bool

    /// Built-in symbols offered in the icon menu (all ship with macOS; nothing is downloaded).
    static let symbols: [(String, String)] = [
        ("Video", "play.rectangle.fill"), ("TV", "tv.fill"), ("Music", "music.note"), ("Headphones", "headphones"),
        ("Mail", "envelope.fill"), ("Chat", "bubble.left.fill"), ("Phone", "phone.fill"), ("Video call", "video.fill"),
        ("Calendar", "calendar"), ("Document", "doc.text.fill"), ("Book", "book.fill"), ("News", "newspaper.fill"),
        ("Web", "globe"), ("Link", "link"), ("Search", "magnifyingglass"), ("Home", "house.fill"),
        ("Star", "star.fill"), ("Heart", "heart.fill"), ("Bolt", "bolt.fill"), ("Idea", "lightbulb.fill"),
        ("Settings", "gearshape.fill"), ("Work", "briefcase.fill"), ("Shopping", "cart.fill"), ("Camera", "camera.fill"),
        ("Photos", "photo.fill"), ("Games", "gamecontroller.fill"), ("Person", "person.fill"), ("Cloud", "cloud.fill"),
    ]

    private var style: KeyStyle { model.config.folder(address.folder)?.slot(page: address.page, slot: address.slot).style ?? .automatic }
    private var automaticTitle: String {
        KeyPresentation.automatic(for: action, config: model.config, micStatus: model.micStatus).title
    }

    var body: some View {
        Section("Appearance") {
            // Label
            Toggle("Show label", isOn: Binding(get: { style.showsLabel }, set: { show in
                var s = styleWithTypedTitle
                s.labelHidden = show ? nil : true
                apply(s)
            }))
            if style.showsLabel {
                LabeledContent("Label") {
                    TextField("Label", text: $titleText, prompt: Text(automaticTitle))
                        .labelsHidden()
                        .focused($titleFocused)
                        .onSubmit { applyTitle() }
                        .onChange(of: titleFocused) { _, focused in if !focused { applyTitle() } }
                        .onChange(of: titleText) { _, _ in if titleFocused { titleEdited = true } }
                }
            }

            // Icons
            LabeledContent("Icon") {
                iconMenu(current: style.icon, automaticLabel: "Automatic",
                         chooseImage: { if let e = model.chooseImageForSelected() { alertMessage = e } },
                         set: setIcon)
            }
            LabeledContent("Pressed icon") {
                iconMenu(current: style.pressedIcon, automaticLabel: "Same as icon",
                         chooseImage: { if let e = model.chooseImageForSelected(pressed: true) { alertMessage = e } },
                         set: setPressedIcon)
            }
            .help("Shown while you hold this key; the normal icon returns on release, or once a hold action runs. Microphone keys already change with their mute state.")

            // Colour
            Toggle("Custom colour", isOn: Binding(get: { style.activeBackground != nil }, set: { on in
                var s = styleWithTypedTitle
                if on {
                    s.backgroundDisabled = nil
                    if s.background == nil { s.background = KeyColor(r: 40, g: 40, b: 40) }
                } else {
                    s.backgroundDisabled = true  // keep the chosen colour for next time
                }
                apply(s)
            }))
            if let bg = style.activeBackground {
                ColorPicker("Background", selection: Binding(get: { color(bg) }, set: { c in
                    var s = style
                    s.background = keyColor(c)
                    s.backgroundDisabled = nil
                    apply(s)
                }), supportsOpacity: false)
            }

            if !style.isDefault {
                Button("Reset Appearance") { titleText = ""; titleEdited = false; apply(.automatic) }
            }
            Text("Tip: for a site like YouTube, save its logo as an image file and choose Image File…, or pick a browser under Open with to show that browser’s icon. Set a second image under Pressed icon if you want the key to change while you hold it.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear(perform: loadTitle)
        // Dragging another key here changes what this address holds without recreating the view.
        .onChange(of: action) { _, _ in loadTitle() }
        .onChange(of: style.title) { _, _ in if !titleEdited { loadTitle() } }
        .onDisappear { if titleEdited { applyTitle(quietly: true) } }
    }

    private func iconMenu(current: KeyIcon?, automaticLabel: String, chooseImage: @escaping () -> Void,
                          set: @escaping (KeyIcon?) -> Void) -> some View {
        Menu(iconDescription(current, automaticLabel: automaticLabel)) {
            Button(automaticLabel) { set(nil) }
            Divider()
            Button("Image File…") { chooseImage() }
            Button("App Icon…") {
                if let app = MacActionPerformer.chooseApplication(title: "Use This App’s Icon") {
                    set(.appIcon(AppRef(bundleIdentifier: app.bundleIdentifier, path: app.path)))
                }
            }
            Menu("Symbol") {
                ForEach(Self.symbols, id: \.1) { name, symbol in
                    Button { set(.symbol(symbol)) } label: { Label(name, systemImage: symbol) }
                }
            }
            Divider()
            Button("No Icon") { set(KeyIcon.none) }
        }
        .fixedSize()
    }

    private func iconDescription(_ icon: KeyIcon?, automaticLabel: String = "Automatic") -> String {
        switch icon {
        case nil: return automaticLabel
        case .symbol(let s)?: return Self.symbols.first { $0.1 == s }?.0 ?? s
        case .appIcon(let a)?: return AppResolver.resolve(bundleIdentifier: a.bundleIdentifier, path: a.path)?.name ?? "App icon"
        case .image?: return "Image"
        case .none?: return "None"
        }
    }

    /// Current style with whatever is typed in the label field (so toggles never lose typing).
    private var styleWithTypedTitle: KeyStyle {
        var s = style
        guard titleEdited else { return s }
        let t = titleText.trimmingCharacters(in: .whitespaces)
        s.title = t.isEmpty ? nil : String(t.prefix(StylePolicy.maxTitleLength))
        return s
    }

    private func loadTitle() {
        titleText = style.title ?? ""
        titleEdited = false
    }

    private func applyTitle(quietly: Bool = false) {
        let s = styleWithTypedTitle
        titleEdited = false
        guard s != style else { return }
        let error = model.setStyle(s, at: address)
        if let error, !quietly { alertMessage = error }
    }

    private func setIcon(_ icon: KeyIcon?) {
        var s = style
        s.icon = icon
        apply(s)
    }

    private func setPressedIcon(_ icon: KeyIcon?) {
        var s = style
        s.pressedIcon = icon
        apply(s)
    }

    private func apply(_ s: KeyStyle) {
        if let e = model.setStyle(s, at: address) { alertMessage = e }
    }

    private func color(_ c: KeyColor?) -> Color {
        guard let c else { return .gray }
        return Color(.sRGB, red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
    }

    private func keyColor(_ c: Color) -> KeyColor {
        let ns = NSColor(c).usingColorSpace(.sRGB) ?? .gray
        func byte(_ v: CGFloat) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
        return KeyColor(r: byte(ns.redComponent), g: byte(ns.greenComponent), b: byte(ns.blueComponent))
    }
}
