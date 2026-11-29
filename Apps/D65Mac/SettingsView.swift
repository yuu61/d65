import D65Agent
import D65Calibration
import SwiftUI

private struct GeneralSettings: View {
    @ObservedObject var agent: AgentModel

    var body: some View {
        Form {
            loginSection
            patchesSection
            dataSection
            diagnosticsSection
        }
        .formStyle(.grouped)
    }

    /// Opening at login, which is what puts a kept correction back after a restart.
    private var loginSection: some View {
        Section {
            Toggle(
                "Open D65 at login",
                isOn: Binding(get: { agent.launchAtLogin }, set: { agent.setLaunchAtLogin($0) }),
            )
            Text("macOS removes a correction when D65 quits. Opening at login reapplies it after a restart.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let error = agent.loginItemError {
                Text(error).font(.caption).foregroundStyle(Theme.warn)
            }
        }
    }

    /// Whether the patches show the session's progress at their bottom edge.
    private var patchesSection: some View {
        Section {
            Toggle("Show progress at the bottom of the patches", isOn: $agent.showsProgressOnPatches)
            Text("""
            A thin line and a short label in the bottom edge of the display being measured, \
            away from the sensor.
            """)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// Where the session records and the kept corrections are on disk.
    private var dataSection: some View {
        Section("Data") {
            LabeledContent("Session records") {
                Button("Show in Finder") { NSWorkspace.shared.open(agent.recordDirectory) }
            }
            LabeledContent("Kept corrections") {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([agent.store.url]) }
            }
        }
    }

    /// Where the DDC diagnostic tests are, since the app does not offer them.
    private var diagnosticsSection: some View {
        Section {
            Text("""
            Diagnostic tests that write to the monitor over DDC (brightness, contrast, gain) \
            are only available from the command line: d65 serve --effect-test.
            """)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

private struct HistoryView: View {
    @ObservedObject var agent: AgentModel

    @State private var records: [ExperimentRecord] = []

    var body: some View {
        Group {
            if records.isEmpty {
                ContentUnavailableView(
                    "No sessions yet",
                    systemImage: "circle.dotted",
                    description: Text("Each calibration, including failed ones, is recorded here."),
                )
            } else {
                Table(records) {
                    TableColumn("Date") { Text($0.startedAt.formatted(date: .abbreviated, time: .shortened)) }
                    TableColumn("Display") { Text($0.display.name) }
                    TableColumn("Result") { record in
                        Text(SessionSummary(record: record).title)
                            .foregroundStyle(record.outcome == .failed ? Theme.warn : .primary)
                    }
                    TableColumn("White error") { record in
                        Text(whiteError(record)).monospacedDigit()
                    }
                    .width(150)
                }
                .contextMenu(forSelectionType: ExperimentRecord.ID.self) { ids in
                    Button("Show in Finder") {
                        NSWorkspace.shared
                            .activateFileViewerSelecting(ids
                                .map { agent.recordDirectory.appendingPathComponent($0.uuidString + ".json") })
                    }
                }
            }
        }
        .onAppear(perform: load)
    }

    /// The white error before the session and, when a correction was found, after it, with the metric.
    private func whiteError(_ record: ExperimentRecord) -> String {
        let baseline = Format.deltaE(record.baselineDeltaE)
        let change = record.bestGains?.isIdentity == false
            ? "\(baseline) → \(Format.deltaE(record.bestDeltaE))"
            : baseline
        return change + " " + record.configuration.metric.label
    }

    private func load() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: agent.recordDirectory,
            includingPropertiesForKeys: nil,
        )) ?? []
        records = files.filter { $0.pathExtension == "json" }
            .compactMap { try? ExperimentRecord.decode(Data(contentsOf: $0)) }
            .sorted { $0.startedAt > $1.startedAt }
    }
}

struct SettingsView: View {
    enum Tab { case general, history }

    @ObservedObject var agent: AgentModel

    @State private var tab: Tab

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings(agent: agent).tabItem { Label("General", systemImage: "gearshape") }.tag(Tab.general)
            HistoryView(agent: agent).tabItem { Label("History", systemImage: "clock") }.tag(Tab.history)
        }
        .frame(width: 560, height: 420)
        .tint(Theme.accent)
    }

    init(agent: AgentModel, tab: Tab) {
        self.agent = agent
        _tab = State(initialValue: tab)
    }
}

extension ExperimentRecord: @retroactive Identifiable {}
