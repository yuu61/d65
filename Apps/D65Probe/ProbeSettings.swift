import D65Link
import D65ProbeSupport
import SwiftUI

/// Everything that isn't the current instruction: haptics, the approach guide, and the sensor.
struct ProbeSettings: View {
    @ObservedObject var model: ProbeModel

    @Environment(\.dismiss) private var dismiss

    private let hapticsFooter: LocalizedStringKey = """
    Taps mark the connection, the start of measuring, each verification pass and the result. \
    None play while a reading is being taken.
    """
    private let approachFooter: LocalizedStringKey = """
    Shows distance and tilt while you bring the phone to the screen. It doesn’t change the \
    measurement, which is taken with the phone flat on the glass, so it’s off by default. \
    The Mac waits for the depth camera to switch off before it samples.
    """

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Strength", selection: $model.hapticStrength) {
                        ForEach(ProbeHapticStrength.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Button("Feel the start cue") { model.previewHaptics() }.disabled(model.hapticStrength == .off)
                } header: { Text("Haptics") } footer: { Text(hapticsFooter) }
                Section {
                    Toggle("TrueDepth approach guide", isOn: $model.approachGuide)
                } header: { Text("Approach guide") } footer: { Text(approachFooter) }
                Section("Help") {
                    Button("Show the guide") { model.showGuide() }
                }
                Section("Sensor") {
                    LabeledContent("Source", value: model.sensorName)
                    LabeledContent("Live reading", value: model.lastReading.map { String(format: "Y %.1f", $0) } ?? "–")
                    LabeledContent("Protocol", value: "v\(Link.protocolVersion)")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
