import SwiftUI
import AppKit
import DeckCore

@main
struct DeckMiniApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("DeckMini", id: "editor") {
            EditorView()
                .environment(model)
                .onAppear { model.start() }
                .frame(minWidth: 880, minHeight: 620)
        }
        .defaultSize(width: 1080, height: 640)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .importExport) {
                Button("Import Layout…") { model.importLayout() }
                Button("Export Layout…") { model.exportLayout() }
            }
            CommandGroup(replacing: .help) {
                Button("Collect Logs…") { LogCollector.collect(logger: model.logger, diagnostics: model.diagnostics()) }
                Button("Reveal Logs in Finder") { LogCollector.reveal(logger: model.logger) }
            }
        }

        Settings {
            SettingsView().environment(model)
        }

        MenuBarExtra {
            MenuBarContent().environment(model)
        } label: {
            Image(systemName: model.micStatus.isMuted ? "mic.slash.fill" : "square.grid.3x2")
                .accessibilityLabel("DeckMini")
                // Also covers a launch where macOS doesn't reopen the editor window.
                .onAppear { model.start() }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // When run as a bare executable (swift run), make sure we get a Dock icon and menus.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    // Keep running in the menu bar when the editor window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(statusLine)
        Text(micLine)
        Divider()
        Button(model.micStatus.isMuted ? "Unmute Microphone" : "Mute Microphone") { model.toggleMicFromMenu() }
            .disabled(!micToggleable)
        Button("Open Editor…") {
            openWindow(id: "editor")
            NSApp.activate()
        }
        SettingsLink { Text("Settings…") }
        Divider()
        Button("Collect Logs…") { LogCollector.collect(logger: model.logger, diagnostics: model.diagnostics()) }
        Divider()
        Button("Quit DeckMini") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private var statusLine: String {
        switch model.connection {
        case .connected(let id): return "\(id.model) connected"
        case .searching, .stopped: return "No Stream Deck connected"
        case .error(let c): return "Device error (\(c))"
        }
    }

    private var micToggleable: Bool {
        switch model.micStatus { case .live, .muted: return true; default: return false }
    }

    private var micLine: String { MicStatusText.describe(model.micStatus) }
}

enum MicStatusText {
    static func describe(_ s: MicStatus) -> String {
        switch s {
        case .noInputDevice: return "Microphone: no input device"
        case .unsupported(let name): return "Microphone: \(name) — unsupported device"
        case .live(let name, _): return "Microphone: \(name) — live"
        case .muted(let name, _): return "Microphone: \(name) — muted"
        case .error(let c): return "Microphone: error (\(c))"
        }
    }

    static func detail(_ s: MicStatus, target: MicTarget = .systemDefault) -> String {
        switch s {
        case .noInputDevice:
            if case .device(_, let name) = target { return "\(name) isn't connected. A laptop's built-in microphone is off while the lid is closed." }
            return "No default input device is selected in System Settings › Sound."
        case .unsupported(let name):
            return "\(name) exposes no writable mute or input-volume control, so DeckMini cannot mute it. Choose a different microphone."
        case .live where target == .all, .muted where target == .all:
            return "Mutes every connected microphone, so it doesn't matter which one an app uses."
        case .live(_, let m), .muted(_, let m):
            return m == .muteProperty
                ? "Uses the device's hardware mute control."
                : "This device has no mute control; DeckMini sets its input volume to zero and restores the exact previous volume when unmuting. While muted, DeckMini keeps the volume at zero. Chrome and other apps hear silence but may not show that you're muted."
        case .error(let c):
            return "CoreAudio reported an error (\(c)). Details are in the logs."
        }
    }
}
