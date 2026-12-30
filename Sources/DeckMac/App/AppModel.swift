import AppKit
import Observation
import DeckCore
import DeckHID

/// Central app state. Main-actor only; HID I/O runs on `DeckDeviceService`'s own thread.
@MainActor
@Observable
final class AppModel {
    // Infrastructure
    let paths: AppPaths
    let logger: DeckLogger
    let store: ConfigStore
    let icons: IconStore
    let appVersion: String
    @ObservationIgnored private var device: DeckDeviceService?
    /// Physical key currently held down; drives the optional pressed icon and highlight.
    @ObservationIgnored private var pressedKey: Int?
    /// Presses not yet known to be a tap, double tap or hold.
    @ObservationIgnored private var presses = PressTracker()
    @ObservationIgnored private let mic: MicrophoneController
    @ObservationIgnored private let micBackend = CoreAudioMicrophoneBackend()
    @ObservationIgnored private var micObserver: MicrophoneObserver?
    @ObservationIgnored private let useMockHID: Bool
    @ObservationIgnored let mockTransport: MockHIDTransport?

    // Persisted config
    private(set) var config: DeckConfig
    var lastSaveError: String?
    var configNotice: String?

    // Device-side navigation (what the physical deck shows)
    private(set) var deviceNavigator: DeckNavigator
    private(set) var connection: DeckDeviceService.ConnectionState = .stopped
    var mirrorEditorOnDeck = false { didSet { if mirrorEditorOnDeck { syncDeviceToEditor() } } }

    // Editor selection
    var editorFolderID: UUID
    var editorPage: PageIndex = .first {
        didSet {
            editingTrigger = .tap
            if mirrorEditorOnDeck { syncDeviceToEditor() }
        }
    }
    var selectedSlot: Int? { didSet { editingTrigger = .tap } }
    /// Which of the selected key's actions the inspector edits (see `activeTrigger`).
    var editingTrigger: KeyTrigger = .tap { didSet { if editingTrigger != oldValue { pendingKind = nil } } }
    /// Action kind chosen in the inspector before it is fully configured (e.g. URL not yet typed).
    var pendingKind: ActionKind?

    // Microphone
    private(set) var micStatus: MicStatus = .noInputDevice
    /// Connected microphones to choose from, and the current choice.
    private(set) var microphones: [MicDeviceInfo] = []
    private(set) var micTarget: MicTarget = .systemDefault
    private(set) var unmutableMics: [String] = []

    init() {
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0-dev"
        appVersion = version
        // DECKMINI_DATA_DIR (development/testing only) keeps config and logs out of the real locations.
        if let dev = ProcessInfo.processInfo.environment["DECKMINI_DATA_DIR"], dev.hasPrefix("/") {
            let base = URL(fileURLWithPath: dev, isDirectory: true)
            paths = AppPaths(configFile: base.appendingPathComponent("config/config.json"),
                             logsDirectory: base.appendingPathComponent("logs", isDirectory: true))
        } else {
            paths = AppPaths.platformDefault()
        }
        var logOptions = DeckLogger.Options()
        logOptions.mirrorToStderr = ProcessInfo.processInfo.environment["DECKMINI_LOG_STDERR"] == "1"
        logger = DeckLogger(directory: paths.logsDirectory, appVersion: version, options: logOptions)
        store = ConfigStore(paths: paths, logger: logger)
        icons = IconStore(paths: paths)
        useMockHID = ProcessInfo.processInfo.environment["DECKMINI_MOCK_HID"] == "1"
        mockTransport = useMockHID ? MockHIDTransport() : nil

        logger.log(.info, .app, "app_launch", [
            "os": .string(DiagnosticsInfo.currentOSVersion),
            "arch": .string(DiagnosticsInfo.currentArchitecture),
            "hid_transport": useMockHID ? "mock" : "hidapi",
        ])

        let loaded = store.load()
        config = loaded.config
        if let err = loaded.recoveredFrom {
            configNotice = "Your configuration could not be read (\(err.code)). " +
                (loaded.createdDefault ? "A new empty configuration was created." : "The previous backup was restored.") +
                " If there was an unreadable file, it was kept next to config.json."
        }
        deviceNavigator = DeckNavigator(config: loaded.config)
        editorFolderID = loaded.config.rootFolderID
        mic = MicrophoneController(backend: micBackend, logger: logger,
                                   stateFile: paths.configDirectory.appendingPathComponent("mic-volumes.json"),
                                   targetFile: paths.configDirectory.appendingPathComponent("mic-choice.json"))
        presses.doubleTapTime = .milliseconds(loaded.config.doubleTapMs)
        cleanUpIcons()

        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdown() }
        }
    }

    func start() {
        guard device == nil else { return }
        ChromiumHelperSetup.updateIfInstalled(in: paths.configDirectory)
        mic.logProbe(reason: "launch")
        refreshMic()
        let observer = MicrophoneObserver(targets: { [weak self] in self?.mic.targets() ?? [] }) { [weak self] devicesChanged in
            guard let self else { return }
            if devicesChanged { self.mic.logProbe(reason: "devices_changed") }
            self.mic.holdMute()
            self.refreshMic()
        }
        observer.start()
        mic.holdMute() // still muted from before a relaunch: keep holding
        micObserver = observer

        let transport: HIDTransport = mockTransport ?? HIDAPITransport()
        mockTransport?.attach()
        let service = DeckDeviceService(transport: transport, logger: logger) { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        service.setBrightness(config.brightness)
        device = service
        service.start()
        logger.log(.info, .hid, "hid_init", ["transport": useMockHID ? "mock" : "hidapi",
                                             "protocol_verified": .bool(StreamDeckMiniProtocol.verifiedOnHardware)])
    }

    func shutdown() {
        finishBrightness()
        device?.stop()
        device = nil
        logger.log(.info, .app, "app_exit")
        logger.flush()
    }

    // MARK: - Device events

    private func handle(_ event: DeckDeviceService.Event) {
        switch event {
        case .stateChanged(let s):
            connection = s
            pressedKey = nil
            presses.cancelAll()
            if case .connected = s {
                KeyRenderer.clearImageCaches()
                renderAllKeys()
            }
        case .keyDown(let key):
            pressedKey = key
            // Settle an earlier key's tap first; it may open a folder and change what this key is.
            for earlier in presses.finishTaps(except: key) { handleKeyPress(earlier) }
            let slot = deviceNavigator.slot(forKey: key)?.key
            follow(presses.keyDown(key, double: slot?.double != nil, hold: slot?.hold != nil), key: key)
            // Immediate navigation has already replaced the face and cleared the press.
            if pressedKey == key { renderKey(key) }
        case .keyUp(let key):
            if pressedKey == key {
                pressedKey = nil
                renderKey(key)
            }
            follow(presses.keyUp(key), key: key)
        }
    }

    private func follow(_ step: PressTracker.Step, key: Int) {
        switch step {
        case .nothing: break
        case .run(let trigger): run(trigger, key: key)
        case .wait(let time, let token):
            Task { [weak self] in
                try? await Task.sleep(for: time)
                guard let self, let trigger = self.presses.elapsed(key, token: token) else { return }
                self.run(trigger, key: key)
            }
        }
    }

    private func run(_ trigger: KeyTrigger, key: Int) {
        guard trigger != .tap else { return handleKeyPress(key) }
        guard let (slot, index) = deviceNavigator.slot(forKey: key), let action = slot[trigger] else { return }
        // Back to the normal look while still held: the sign that the hold registered.
        if trigger == .hold, pressedKey == key {
            pressedKey = nil
            renderKey(key)
        }
        perform(action, slot: index, opener: slot.opener, trigger: trigger)
    }

    /// Navigate or run the key's tap action.
    func handleKeyPress(_ key: Int) {
        let outcome = deviceNavigator.press(key: key)
        switch outcome {
        case .none:
            if key == DeckLayout.backKey, deviceNavigator.isAtRoot {
                logger.log(.debug, .navigation, "back_at_root")
            }
        case .navigated(let ev):
            // The held key has been replaced by the new folder/page; do not leave a
            // pressed highlight on whatever now occupies that physical position.
            pressedKey = nil
            presses.cancelAll()
            switch ev {
            case .enteredFolder(let id):
                logger.log(.info, .navigation, "folder_enter", ["folder_id": .string(id.uuidString), "depth": .int(deviceNavigator.backStack.count)])
            case .back(let id, let page):
                logger.log(.info, .navigation, "folder_back", ["folder_id": .string(id.uuidString), "page": .int(page.rawValue + 1)])
            case .pageChanged(let page):
                logger.log(.info, .navigation, "page_change", ["folder_id": .string(deviceNavigator.currentFolderID.uuidString), "page": .int(page.rawValue + 1)])
            }
            renderAllKeys()
        case .perform(let action, let slot):
            perform(action, slot: slot, opener: deviceNavigator.slot(forKey: key)?.key.opener)
        }
    }

    /// `opener`: what the key opens, for `minimize` and `quit`.
    /// `showFailure`: also tell the user in the editor (for Try It); otherwise failures are only logged.
    func perform(_ action: Action, slot: Int, opener: Action? = nil, trigger: KeyTrigger = .tap, showFailure: Bool = false) {
        let start = Date()
        var fields: [String: LogValue] = ["slot": .int(slot), "action_type": .string(action.typeName),
                                          "folder_id": .string(deviceNavigator.currentFolderID.uuidString)]
        if trigger != .tap { fields["trigger"] = .string(trigger.rawValue) }
        if case .openURL(let url, let browser) = action {
            fields["url"] = .url(url)
            if let bid = browser?.bundleIdentifier { fields["browser"] = .string(bid) }
            if browser?.profileDirectory != nil { fields["browser_profile"] = true }
        }
        logger.log(.info, .action, "action_started", fields)
        func done(_ error: String?, warning: String? = nil, restored: Bool = false) {
            var f = fields
            if restored { f["restored"] = true }
            if let warning { f["warning_code"] = .string(warning) }
            f["duration_ms"] = .int(Int(Date().timeIntervalSince(start) * 1000))
            f["result"] = error == nil ? "ok" : "failed"
            if let error { f["error_code"] = .string(error) }
            if let error, showFailure { configNotice = Self.describeFailure(error) }
            logger.log(error == nil ? .info : .error, .action, error == nil ? "action_completed" : "action_failed", f)
        }
        switch action {
        case .openURL(let url, let browser):
            Task {
                do { let note = try await MacActionPerformer.openURL(url, browser: browser); done(nil, warning: note.warningCode, restored: note.restored) }
                catch { done((error as? MacActionPerformer.Failure)?.code ?? "E_OPEN_FAILED") }
            }
        case .openApplication(let bid, let path, let profile):
            Task {
                do { let note = try await MacActionPerformer.openApplication(bundleIdentifier: bid, path: path, profile: profile); done(nil, warning: note.warningCode, restored: note.restored) }
                catch { done((error as? MacActionPerformer.Failure)?.code ?? "E_OPEN_FAILED") }
            }
        case .toggleMicrophoneMute:
            do { _ = try mic.toggle(); done(nil) }
            catch { done((error as? MicError)?.code ?? "E_MIC_UNKNOWN") }
            refreshMic()
        case .minimize:
            Task {
                do { try await MacActionPerformer.toggleHidden(opener); done(nil) }
                catch { done((error as? MacActionPerformer.Failure)?.code ?? "E_OPEN_FAILED") }
            }
        case .quit:
            Task {
                do { try await MacActionPerformer.quit(opener); done(nil) }
                catch { done((error as? MacActionPerformer.Failure)?.code ?? "E_APP_CANNOT_QUIT") }
            }
        case .openFolder, .empty:
            done(nil)
        }
    }

    /// Put the browser extension in a folder, show it in Finder, and say how to add it.
    func setUpChromiumHelper(profileName: String) {
        do {
            let folder = try ChromiumHelperSetup.install(into: paths.configDirectory)
            logger.log(.info, .config, "helper_setup", ["result": "ok"])
            NSWorkspace.shared.activateFileViewerSelecting([folder])
            showAlert("Add DeckMini Helper to “\(profileName)”", """
                1. In your browser, open a window of that profile and go to chrome://extensions
                2. Turn on Developer mode (top right) and leave it on.
                3. Drag the “\(folder.lastPathComponent)” folder from Finder onto that page, or click Load unpacked and choose it.

                Do this once in each profile you want to minimize or close on its own. The extension can only minimize, show and close windows; it can't see your pages or use the internet.
                """)
        } catch {
            logger.log(.warning, .config, "helper_setup", ["result": "failed", "error_code": "E_HELPER_SETUP"])
            showAlert("Could not prepare the helper", "\(error.localizedDescription)")
        }
    }

    private static func describeFailure(_ code: String) -> String {
        switch code {
        case "E_APP_NOT_FOUND": return "That app wasn’t found on this Mac."
        case "E_APP_NOT_RUNNING": return "That app isn’t open, so there is nothing to do."
        case "E_APP_CANNOT_QUIT": return "That app can’t be quit from DeckMini."
        case "E_MIC_NO_DEVICE", "E_MIC_UNSUPPORTED": return "This Mac’s current microphone can’t be muted by DeckMini (\(code))."
        default: return "That key’s action didn’t work (\(code))."
        }
    }

    func toggleMicFromMenu() { perform(.toggleMicrophoneMute, slot: -1) }

    /// Ignored while muted: the old microphone would stay muted with nothing left to unmute it.
    func setMicTarget(_ target: MicTarget) {
        guard !micStatus.isMuted, target != mic.target else { return }
        mic.target = target
        micObserver?.observeTargets()
        mic.logProbe(reason: "target_changed")
        mic.holdMute()
        refreshMic()
    }

    private func refreshMic() {
        microphones = micBackend.inputDevices()
        micTarget = mic.target
        unmutableMics = mic.uncontrollableNames()
        let new = mic.status()
        if new != micStatus {
            micStatus = new
            renderAllKeys()
        }
    }

    // MARK: - Rendering to device

    func renderAllKeys() {
        guard let device, connection.isConnected else { return }
        for (key, face) in deviceNavigator.keyFaces().enumerated() {
            let a = KeyPresentation.appearance(for: face, config: config, micStatus: micStatus, icons: icons,
                                               pressed: pressedKey == key)
            device.setKeyImage(key, KeyRenderer.deviceImage(a))
        }
    }

    /// Redraw one physical key (used for press/release feedback without touching the rest).
    private func renderKey(_ key: Int) {
        guard let device, connection.isConnected else { return }
        let faces = deviceNavigator.keyFaces()
        guard faces.indices.contains(key) else { return }
        let a = KeyPresentation.appearance(for: faces[key], config: config, micStatus: micStatus, icons: icons,
                                           pressed: pressedKey == key)
        device.setKeyImage(key, KeyRenderer.deviceImage(a))
    }

    // Keep the live slider separate from the persisted layout. Only the
    // brightness feature report changes while dragging, never the key images.
    private var previewBrightness: Int?
    @ObservationIgnored private var brightnessTask: Task<Void, Never>?
    @ObservationIgnored private var draggingBrightness = false
    var brightness: Int { previewBrightness ?? config.brightness }

    func beginBrightness() {
        brightnessTask?.cancel()
        draggingBrightness = true
    }

    func setBrightness(_ value: Int) {
        let next = max(0, min(100, value))
        guard next != brightness else { return }
        previewBrightness = next
        device?.setBrightness(next)
        guard !draggingBrightness else { return }
        // Keyboard and accessibility adjustments may have no drag-end event.
        brightnessTask?.cancel()
        brightnessTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            self?.finishBrightness()
        }
    }

    func finishBrightness() {
        draggingBrightness = false
        brightnessTask?.cancel()
        brightnessTask = nil
        guard let next = previewBrightness else { return }
        previewBrightness = nil
        guard next != config.brightness else { return }
        var updated = config
        updated.brightness = next
        do {
            try store.save(updated)
            config = updated
            deviceNavigator.updateConfig(updated)
            lastSaveError = nil
        } catch {
            device?.setBrightness(config.brightness)
            lastSaveError = String(describing: error)
            configNotice = "The brightness could not be saved. \(error)"
        }
    }

    func setDoubleTapTime(_ ms: Int) {
        var c = config
        c.doubleTapMs = min(max(ms, DeckConfig.doubleTapRange.lowerBound), DeckConfig.doubleTapRange.upperBound)
        guard c != config else { return }
        if !commit(c) { configNotice = "The double-tap time could not be saved. \(lastSaveError ?? "")" }
    }

    private func syncDeviceToEditor() {
        pressedKey = nil
        presses.cancelAll()
        deviceNavigator.show(folder: editorFolderID, page: editorPage)
        renderAllKeys()
    }

    // MARK: - Editing

    var editorFolder: Folder? { config.folder(editorFolderID) }
    var selectedAddress: SlotAddress? { selectedSlot.map { SlotAddress(folder: editorFolderID, page: editorPage, slot: $0) } }
    var selectedAction: Action? { selectedSlot.map { editorFolder?.action(page: editorPage, slot: $0) ?? .empty } }
    var selectedKey: Slot? { selectedSlot.flatMap { editorFolder?.slot(page: editorPage, slot: $0) } }
    /// An empty key has nothing to add extra actions to.
    var activeTrigger: KeyTrigger { selectedAction?.isEmpty == false ? editingTrigger : .tap }
    var selectedStyle: KeyStyle { selectedSlot.map { editorFolder?.slot(page: editorPage, slot: $0).style ?? .automatic } ?? .automatic }
    var editorLayout: FolderLayout { config.layout(of: editorFolderID) }

    /// Validate, save, and propagate a new config. Returns false (and keeps the old config) on failure.
    @discardableResult
    func commit(_ newConfig: DeckConfig) -> Bool {
        var newConfig = newConfig
        if let previewBrightness { newConfig.brightness = previewBrightness }
        do {
            try store.save(newConfig)
            previewBrightness = nil
            brightnessTask?.cancel()
            KeyRenderer.clearImageCaches()
            AppResolver.clearCache()
            config = newConfig
            presses.doubleTapTime = .milliseconds(newConfig.doubleTapMs)
            lastSaveError = nil
            presses.cancelAll()
            deviceNavigator.updateConfig(newConfig)
            if newConfig.folder(editorFolderID) == nil { editorFolderID = newConfig.rootFolderID; editorPage = .first }
            renderAllKeys()
            return true
        } catch {
            lastSaveError = "\(error)"
            return false
        }
    }

    func edit(_ change: (inout DeckConfig) throws -> Void) -> String? {
        var c = config
        do {
            try change(&c)
        } catch let e as ConfigEditError {
            logger.log(.warning, .config, "config_edit_rejected", ["error_code": .string("\(e)")])
            return Self.describe(e)
        } catch {
            return "\(error)"
        }
        return commit(c) ? nil : (lastSaveError ?? "Save failed")
    }

    static func describe(_ e: ConfigEditError) -> String {
        switch e {
        case .folderNotFound: return "That folder no longer exists."
        case .slotOutOfRange: return "Invalid slot."
        case .cannotDeleteRoot: return "The top-level folder cannot be deleted."
        case .slotOccupied: return "That slot is already in use."
        case .invalidAction(ActionValidationError.needsOpener.code): return ActionValidationError.needsOpener.description
        case .invalidAction(let code): return code == "move would break folder tree"
            ? "A folder cannot be moved inside itself." : "Invalid action (\(code))."
        case .emptyName: return "Enter a name."
        case .slotEmpty: return "Choose an action for this key first."
        case .invalidStyle(let code): return "Invalid appearance (\(code))."
        case .folderFull: return "This folder has no empty slots."
        case .folderDepthLimit:
            return "Subfolders are the deepest level (Home → Folder → Subfolder). " +
                "This subfolder can hold actions but no more folders."
        }
    }

    /// Set the tap, double-tap or hold action, whichever the inspector is editing.
    func setSelectedAction(_ action: Action) -> String? {
        guard let addr = selectedAddress else { return nil }
        if activeTrigger != .tap { return setSelectedExtra(action) }
        editingTrigger = .tap
        let r = edit { try $0.setAction(action, folder: addr.folder, page: addr.page, slot: addr.slot) }
        if r == nil { pendingKind = nil }
        return r
    }

    /// Make the trigger being edited minimize or quit what the key opens.
    func setSelectedAppControl(_ control: Action) -> String? {
        guard let addr = selectedAddress else { return nil }
        let r = edit { try $0.setAppControl(control, on: activeTrigger, folder: addr.folder, page: addr.page, slot: addr.slot) }
        if r == nil { pendingKind = nil }
        return r
    }

    func copyExtras(from old: Slot) -> String? {
        guard let addr = selectedAddress else { return nil }
        return edit { try $0.copyExtras(from: old, folder: addr.folder, page: addr.page, slot: addr.slot) }
    }

    /// Set or remove (nil) the double-tap or hold action being edited.
    func setSelectedExtra(_ action: Action?) -> String? {
        guard let addr = selectedAddress, activeTrigger != .tap else { return nil }
        let r = edit { try $0.setExtra(action, on: activeTrigger, folder: addr.folder, page: addr.page, slot: addr.slot) }
        if r == nil { pendingKind = nil }
        return r
    }

    func clearSelected() {
        guard let addr = selectedAddress else { return }
        if let e = edit({ try $0.clearSlot(folder: addr.folder, page: addr.page, slot: addr.slot) }) { configNotice = e }
        editingTrigger = .tap
        pendingKind = nil
    }

    /// True when another folder may be placed inside `parent`.
    func canCreateSubfolder(in parent: UUID) -> Bool {
        (config.depth(of: parent) ?? FolderPolicy.maxDepth) < FolderPolicy.maxDepth
    }

    /// "Home" / "Folder" / "Subfolder" for the given folder.
    func folderTerm(for id: UUID) -> String {
        FolderPolicy.term(forDepth: config.depth(of: id) ?? 0)
    }

    /// Context-aware label for the command that creates a folder inside `parent`.
    func folderCreationLabel(in parent: UUID) -> String {
        FolderPolicy.creationLabel(forParentDepth: config.depth(of: parent) ?? 0)
    }

    @discardableResult
    func createFolder(in folder: UUID, page: PageIndex, slot: Int, name: String? = nil) -> String? {
        let defaultName = folderCreationLabel(in: folder)
        return edit { try $0.createSubfolder(named: name ?? defaultName, in: folder, page: page, slot: slot) }
    }

    /// Create a subfolder in the first empty slot of `parent`.
    func createFolderInFirstEmptySlot(parent: UUID) -> String? {
        guard let f = config.folder(parent) else { return "Folder not found." }
        guard canCreateSubfolder(in: parent) else { return Self.describe(.folderDepthLimit) }
        guard let free = config.firstEmptySlot(in: parent) else {
            let cap = config.layout(of: parent).capacity
            return "“\(f.name)” has no empty slots (\(cap) of \(cap) used)."
        }
        return createFolder(in: parent, page: free.page, slot: free.slot)
    }

    // MARK: - Key appearance

    func setSelectedStyle(_ style: KeyStyle) -> String? {
        guard let addr = selectedAddress else { return nil }
        return edit { try $0.setStyle(style, folder: addr.folder, page: addr.page, slot: addr.slot) }
    }

    func setStyle(_ style: KeyStyle, at addr: SlotAddress) -> String? {
        edit { try $0.setStyle(style, folder: addr.folder, page: addr.page, slot: addr.slot) }
    }

    /// Ask for an image file, import it, and use it as the selected key's icon.
    /// `pressed` targets the icon shown while the key is held instead of the normal icon.
    func chooseImageForSelected(pressed: Bool = false) -> String? {
        do {
            guard let id = try IconImporter.chooseAndImport(into: icons) else { return nil }
            logger.log(.info, .config, "icon_import", ["result": "ok", "pressed": .bool(pressed)])
            var style = selectedStyle
            if pressed {
                style.pressedIcon = .image(id: id)
            } else {
                style.icon = .image(id: id)
            }
            return setSelectedStyle(style)
        } catch {
            logger.log(.warning, .config, "icon_import", ["result": "failed", "error_code": "E_ICON_IMPORT"])
            return "\(error)"
        }
    }

    /// Remove imported images no longer used by the config or its backup.
    private func cleanUpIcons() {
        // Keep images mentioned in any saved config file (backup, pre-import copies, set-aside
        // unreadable files), so restoring one works. If one can't be read, delete nothing.
        guard let mentioned = IconStore.idsMentioned(inConfigsAt: paths.configDirectory) else { return }
        let keep = config.referencedImageIDs.union(mentioned)
        let removed = icons.removeUnreferenced(keeping: keep)
        if removed > 0 { logger.log(.info, .config, "icon_cleanup", ["removed": .int(removed)]) }
    }

    // MARK: - Export / import layout

    /// File → Export Layout…: one `.deckmini` file with the layout and its imported icons.
    func exportLayout() {
        let panel = NSSavePanel()
        panel.title = "Export Layout"
        panel.message = "Saves your folders, keys and key images to one file you can import on another Mac. Links are included in full, so check them before sharing the file."
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "DeckMini Layout \(f.string(from: Date())).\(LayoutArchive.fileExtension)"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, var url = panel.url else { return }
        if url.pathExtension.lowercased() != LayoutArchive.fileExtension {
            url.appendPathExtension(LayoutArchive.fileExtension)
        }
        do {
            let data = try LayoutArchive.export(config: config, icons: icons, appVersion: appVersion)
            try data.write(to: url, options: [.atomic])
            logger.log(.info, .config, "layout_export", ["result": "ok", "folders": .int(config.folders.count),
                                                         "images": .int(config.referencedImageIDs.count)])
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            logger.log(.error, .config, "layout_export", ["result": "failed", "error_code": "E_LAYOUT_WRITE"])
            showAlert("Could not export the layout", (error as? LayoutArchive.ArchiveError)?.description ?? error.localizedDescription)
        }
    }

    /// File → Import Layout…: replaces the current layout after confirmation. The current
    /// layout is first saved as `config.before-import-<date>.json` next to config.json.
    func importLayout() {
        let panel = NSOpenPanel()
        panel.title = "Import Layout"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        // Filter by extension directly: a content-type filter only works once macOS has
        // registered DeckMini's file type, which isn't guaranteed (e.g. right after install).
        let filter = LayoutFileFilter()
        panel.delegate = filter
        let response = panel.runModal()
        panel.delegate = nil
        guard response == .OK, let url = panel.url,
              url.pathExtension.lowercased() == LayoutArchive.fileExtension else { return }

        let imported: LayoutArchive.Imported
        do {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= LayoutArchive.maxArchiveBytes else { throw LayoutArchive.ArchiveError.tooLarge }
            imported = try LayoutArchive.read(Data(contentsOf: url))
        } catch {
            let e = error as? LayoutArchive.ArchiveError
            logger.log(.warning, .config, "layout_import", ["result": "rejected", "error_code": .string(e?.code ?? "E_LAYOUT_READ")])
            showAlert("Could not import this layout", e?.description ?? error.localizedDescription)
            return
        }

        let keys = imported.config.folders.reduce(0) { $0 + $1.usedSlotCount }
        let confirm = NSAlert()
        confirm.messageText = "Replace your current layout?"
        confirm.informativeText = "The imported layout has \(imported.config.folders.count) folder(s) and \(keys) key(s). " +
            "Your current layout will be saved as a backup next to DeckMini's config file first."
        // A layout chooses what its keys open, so point out anything that isn't a normally installed app.
        let unusual = LayoutPortability.appsInUnusualPlaces(imported.config)
        if !unusual.isEmpty {
            confirm.informativeText += "\n\nSome keys open apps from outside the Applications folder. Only continue if you trust this file:\n" +
                unusual.prefix(5).joined(separator: "\n") + (unusual.count > 5 ? "\nand \(unusual.count - 5) more" : "")
        }
        confirm.addButton(withTitle: "Replace")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        // 1. Keep a copy of what we're replacing.
        let stamp: String = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"; return f.string(from: Date()) }()
        let backup = paths.configDirectory.appendingPathComponent("config.before-import-\(stamp).json")
        do { try ConfigStore.encode(config).write(to: backup, options: [.atomic]) } catch {
            showAlert("Could not back up your current layout", "Nothing was changed. \(error.localizedDescription)")
            return
        }
        // 2. Images first, so keys never point at an image that isn't there yet.
        var newConfig = imported.config
        do { try icons.storeImported(imported.icons, config: &newConfig) } catch {
            showAlert("Could not save the layout's images", "Nothing was changed. \(error)")
            return
        }
        // 3. Swap the layout in (validated again by the store).
        // These belong to this Mac and its user, not the layout.
        newConfig.brightness = config.brightness
        newConfig.doubleTapMs = config.doubleTapMs
        guard commit(newConfig) else {
            showAlert("Could not import this layout", lastSaveError ?? "Save failed. Nothing was changed.")
            return
        }
        openInEditor(folder: newConfig.rootFolderID)
        let report = LayoutPortability.report(for: newConfig)
        logger.log(.info, .config, "layout_import", [
            "result": "ok", "folders": .int(newConfig.folders.count), "keys": .int(keys),
            "images": .int(imported.icons.count), "missing_images": .int(imported.missingIcons.count),
            "missing_apps": .int(report.missingApps.count), "missing_profiles": .int(report.missingProfiles),
            "migrated_from": .int(imported.migratedFrom ?? newConfig.version),
        ])
        var notes: [String] = []
        if !report.missingApps.isEmpty {
            notes.append("These apps aren't installed on this Mac, so their keys won't work until they are: \(report.missingApps.joined(separator: ", ")).")
        }
        if report.missingProfiles > 0 {
            notes.append("\(report.missingProfiles) key(s) use a browser profile that doesn't exist here. Open those keys and pick a profile; until then they open the browser's last-used profile.")
        }
        if !imported.missingIcons.isEmpty {
            notes.append("\(imported.missingIcons.count) key image(s) were missing from the file; those keys use their automatic icon.")
        }
        showAlert("Layout imported", notes.isEmpty ? "Everything in the layout is available on this Mac." : notes.joined(separator: "\n\n"))
    }

    private func showAlert(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    func renameFolder(_ id: UUID, to name: String) -> String? { edit { try $0.renameFolder(id, to: name) } }
    func deleteFolder(_ id: UUID) -> String? { edit { try $0.deleteFolder(id) } }

    func moveSlot(from: SlotAddress, to: SlotAddress) -> String? {
        let r = edit { try $0.moveSlot(from: from, to: to) }
        if r == nil {
            // Select the key where it landed if that is the page on screen.
            selectedSlot = (to.folder == editorFolderID && to.page == editorPage) ? to.slot : nil
            pendingKind = nil
        }
        return r
    }

    /// Move a key into the first empty slot of a folder (optionally on a specific page).
    func moveToFirstEmptySlot(from: SlotAddress, folder: UUID, page: PageIndex?) -> String? {
        guard let f = config.folder(folder) else { return "Folder not found." }
        let layout = config.layout(of: folder)
        let pages = page.map { [$0] } ?? layout.pages
        for p in pages where p.rawValue < layout.pageCount {
            if let s = f[p].slots.firstIndex(where: \.isEmpty) {
                let to = SlotAddress(folder: folder, page: p, slot: s)
                if to == from { return nil }
                return moveSlot(from: from, to: to)
            }
        }
        return page != nil ? "\(page!.displayName) of “\(f.name)” is full." : "“\(f.name)” is full."
    }

    func linkAddress(of folderID: UUID) -> SlotAddress? {
        for f in config.folders {
            for page in PageIndex.allCases {
                guard page.rawValue < f.pages.count else { continue }
                if let s = f[page].slots.firstIndex(where: { $0.action == .openFolder(folderID) }) {
                    return SlotAddress(folder: f.id, page: page, slot: s)
                }
            }
        }
        return nil
    }

    func openInEditor(folder id: UUID) {
        editorFolderID = id
        editorPage = .first
        selectedSlot = nil
        pendingKind = nil
        if mirrorEditorOnDeck { syncDeviceToEditor() }
    }

    // MARK: - Diagnostics

    var connectionDescription: String {
        switch connection {
        case .stopped: return "stopped"
        case .searching: return "no_device"
        case .connected: return "connected"
        case .error(let code): return "error:\(code)"
        }
    }

    func diagnostics() -> DiagnosticsInfo {
        var model: String?, firmware: String?
        if case .connected(let id) = connection { model = id.model; firmware = id.firmware }
        return DiagnosticsInfo(
            appVersion: appVersion,
            osVersion: DiagnosticsInfo.currentOSVersion,
            architecture: DiagnosticsInfo.currentArchitecture,
            deviceConnection: connectionDescription,
            deviceModel: model,
            deviceFirmware: firmware,
            hidCapability: useMockHID ? "mock_transport" : "hidapi_0.15.0-pre",
            permissionState: [
                "input_monitoring": "unknown",
                "accessibility": "not_requested",
                "microphone": "not_requested",
                "app_sandbox": "disabled",
            ],
            microphoneStatus: Self.describe(micStatus),
            protocolVerifiedOnHardware: StreamDeckMiniProtocol.verifiedOnHardware,
            notes: ["In use on a real Stream Deck Mini; the full hardware checklist is not complete."])
    }

    static func describe(_ s: MicStatus) -> String {
        switch s {
        case .noInputDevice: return "no_input_device"
        case .unsupported: return "unsupported"
        case .live(_, let m): return "live(\(m.rawValue))"
        case .muted(_, let m): return "muted(\(m.rawValue))"
        case .error(let c): return "error(\(c))"
        }
    }
}

extension KeyTrigger {
    var label: String {
        switch self {
        case .tap: return "Tap"
        case .double: return "Double Tap"
        case .hold: return "Hold"
        }
    }
}

extension Slot {
    /// E.g. ["Double Tap: Minimize / Show", "Hold: Quit App"].
    var extraDescriptions: [String] {
        [KeyTrigger.double, .hold].compactMap { t in self[t].map { "\(t.label): \(ActionKind($0).label)" } }
    }
}

enum ActionKind: String, CaseIterable, Identifiable {
    case empty, url, application, browserProfile, minimize, quit, microphone, folder
    var id: String { rawValue }

    var label: String {
        switch self {
        case .empty: return "Empty"
        case .url: return "Open URL"
        case .application: return "Open Application"
        case .browserProfile: return "Browser Profile"
        case .minimize: return "Minimize / Show"
        case .quit: return "Quit App"
        case .microphone: return "Toggle Microphone"
        case .folder: return "Folder Key"
        }
    }

    var symbol: String {
        switch self {
        case .empty: return "square.dashed"
        case .url: return "globe"
        case .application: return "app"
        case .browserProfile: return "person.crop.circle"
        case .minimize: return "minus.rectangle"
        case .quit: return "power"
        case .microphone: return "mic"
        case .folder: return "folder"
        }
    }

    init(_ action: Action) {
        switch action {
        case .empty: self = .empty
        case .openURL: self = .url
        case .openApplication(_, _, let profile): self = profile == nil ? .application : .browserProfile
        case .minimize: self = .minimize
        case .quit: self = .quit
        case .toggleMicrophoneMute: self = .microphone
        case .openFolder: self = .folder
        }
    }
}
