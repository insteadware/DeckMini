import SwiftUI
import DeckCore

/// DeckMini › Settings… (⌘,).
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let ms = model.config.doubleTapMs
        let seconds = (Double(ms) / 1000).formatted(.number.precision(.fractionLength(1)))
        Form {
            Section("Double tap") {
                LabeledContent("Time between taps") {
                    Text("\(seconds) s").monospacedDigit()
                }
                Slider(value: Binding(get: { Double(model.config.doubleTapMs) }, set: { model.setDoubleTapTime(Int($0.rounded())) }),
                       in: Double(DeckConfig.doubleTapRange.lowerBound)...Double(DeckConfig.doubleTapRange.upperBound), step: 100) {
                    Text("Time between taps")
                } minimumValueLabel: { Text("Short") } maximumValueLabel: { Text("Long") }
                    .labelsHidden()
                    .accessibilityValue("\(seconds) seconds")
                Text("How long you have to tap a key a second time. A longer time makes double taps easier, but a single tap on those keys waits that long before it runs. Keys without a double-tap action aren’t affected.")
                    .font(.caption).foregroundStyle(.secondary)
                if ms != DeckConfig.defaultDoubleTapMs {
                    Button("Use Default") { model.setDoubleTapTime(DeckConfig.defaultDoubleTapMs) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420, height: 270)
    }
}
