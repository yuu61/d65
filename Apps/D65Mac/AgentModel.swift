import AppKit
import D65Agent
import D65Calibration
import D65Core
import D65Desktop
import D65Display
import D65MacRuntime
import Observation
import ServiceManagement
import SwiftUI

/// The Mac shell around `CorrectionAgent`, which holds each display's correction for as long as the
/// app runs. This wires it to AppKit's display and wake notifications and a poll timer, and adds what
/// only the Mac app has: the login item, settings, and how a display's state reads in the menu.
@MainActor
final class AgentModel: ObservableObject {
    typealias Row = DisplayStatus
    typealias HardwareControls = CorrectionAgent.HardwareControls

    @AppStorage("showsProgressOnPatches") var showsProgressOnPatches = true

    let core: CorrectionAgent
    /// Shared with the session flow, which lists displays and reads their settings through it.
    let platform: MacAgentPlatform
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var loginItemError: String?

    /// Imported primary spectra per display, for targets seen by a viewer other than the probe's observer.
    let spectraStore: PrimarySpectraStore
    let recordDirectory: URL

    private var poll: Timer?
    /// The display-change and wake observers. Like the poll timer they last as long as this
    /// model, which lives for the whole run of the app.
    private var observers: [NSObjectProtocol] = []

    var rows: [Row] {
        core.rows
    }

    var hardwareControls: [String: HardwareControls] {
        core.hardwareControls
    }

    var controlsPaused: Bool {
        core.controlsPaused
    }

    var controlGeneration: UUID {
        core.controlGeneration
    }

    /// Displays whose correction is on the screen right now (held or previewed).
    var heldCount: Int {
        core.heldCount
    }

    var store: CorrectionStore {
        core.store
    }

    var menuBarSymbol: String {
        switch core.summary {
        case .error:
            "exclamationmark.circle"

        case .stale:
            "circle.dotted"

        case .holding:
            "circle.inset.filled"

        case .idle:
            "circle"
        }
    }

    /// `holdsDisplays: false` reads the store and the monitors but never writes a gamma table
    /// (used by the debug showcase, which may run beside the real agent).
    init(holdsDisplays: Bool) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("D65", isDirectory: true)
        let agentPlatform = MacAgentPlatform()
        platform = agentPlatform
        core = CorrectionAgent(
            platform: agentPlatform,
            store: CorrectionStore(url: support.appendingPathComponent("Corrections.json")),
            log: UnifiedAgentLog(),
            holdsDisplays: holdsDisplays,
        )
        spectraStore = PrimarySpectraStore(url: support.appendingPathComponent("PrimarySpectra.json"))
        recordDirectory = support.appendingPathComponent("Experiments", isDirectory: true)
        republishCoreChanges()
        core.start()
        guard holdsDisplays else {
            return
        }
        let screensChanged = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main,
        ) { [weak self] _ in
            Task { @MainActor in self?.core.displaysReconfigured() }
        }
        let woke = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main,
        ) { [weak self] _ in
            Task { @MainActor in _ = self?.core.systemDidWake() }
        }
        observers = [screensChanged, woke]
        poll = Timer.scheduledTimer(withTimeInterval: CorrectionAgent.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in _ = self?.core.pollMonitorSettings() }
        }
    }

    // MARK: User actions

    func loadHardwareControls(for display: DisplayInfo) async {
        await core.loadHardwareControls(for: display)
    }

    func adjust(_ control: MonitorAdjustment, to value: UInt16, for display: DisplayInfo) async {
        await core.adjust(control, to: value, for: display)
    }

    func setEnabled(_ enabled: Bool, for row: Row) {
        core.setEnabled(enabled, for: row.id)
    }

    func removeCorrection(for row: Row) {
        core.removeCorrection(for: row.id)
    }

    /// Reset the system ColorSync tables, for the one state where D65 can't vouch for the display.
    func resetDisplayColours() {
        core.resetDisplayColours()
    }

    // MARK: Session hand-off

    /// The engine must capture the display's original table, so any held correction steps aside.
    func prepareForCalibration(identity: String) async {
        await core.prepareForCalibration(identity: identity)
    }

    func preview(_ record: ExperimentRecord) {
        core.preview(record)
    }

    func compareDuringReview(original: Bool, identity: String) {
        core.compare(original: original, identity: identity)
    }

    func keep(_ record: ExperimentRecord) {
        core.keep(record)
    }

    /// Drop any preview and return the display to its stored correction, if it has one.
    func finishCalibration() {
        _ = core.finishCalibration()
    }

    /// Returns how many displays could not be restored.
    @discardableResult
    func releaseAll() -> Int {
        core.releaseAll()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
        } catch {
            loginItemError = "macOS refused: \(error.localizedDescription)"
            Log.lifecycle.error("""
            launch at login \(enabled ? "register" : "unregister", privacy: .public) failed: \
            \(String(describing: error), privacy: .public)
            """)
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        Log.lifecycle.notice("""
        launch at login is \(self.launchAtLogin ? "on" : "off", privacy: .public) \
        (status \(SMAppService.mainApp.status.rawValue))
        """)
    }

    /// SwiftUI already tracks `core` where a view reads it; this also tells anything subscribed to
    /// this object, so it behaves as it did when the agent's state lived here.
    private func republishCoreChanges() {
        withObservationTracking {
            _ = core.rows
            _ = core.hardwareControls
            _ = core.controlsPaused
            _ = core.controlGeneration
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.objectWillChange.send()
                self?.republishCoreChanges()
            }
        }
    }
}

/// The menu's glyph for a display. Its status line and note come from D65Desktop, shared with Windows.
extension DisplayStatus {
    var glyph: WhitePointGlyph.Mode {
        if error != nil {
            return .critical
        }
        switch hold {
        case .held, .previewing:
            return stale == nil ? .held : .stale

        case .paused:
            return .paused

        case .inactive:
            return .uncorrected
        }
    }
}
