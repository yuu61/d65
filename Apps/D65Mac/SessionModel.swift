import AppKit
import D65Agent
import D65Calibration
import D65Core
import D65Desktop
import D65Display
import D65Host
import D65MacRuntime
import Observation
import SwiftUI

enum Accessibility {
    static func announce(_ text: String) {
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue],
        )
    }
}

/// Keep the session window off the display being measured, when there is another one.
enum SessionWindowPlacement {
    static let identifier = "session"

    @MainActor
    static func moveAway(from displayID: UInt32) {
        guard
            let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(identifier) == true }),
            let other = NSScreen.screens.first(where: { screen in
                (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32) != displayID
            })
        else {
            return
        }
        let frame = other.visibleFrame
        window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
    }
}

/// The Mac shell around `SessionFlow`, which runs one calibration session: Prepare → Connect →
/// Place → Measure → Review. This builds the Mac probe host, remembers the user's choices, and does
/// what the flow asks of AppKit (bring the app forward, VoiceOver, keep the window off the display).
@MainActor
final class SessionModel: ObservableObject {
    typealias Step = SessionFlow.Step

    let agent: AgentModel
    let flow: SessionFlow
    var onClose: (() -> Void)?

    // MARK: State, as the session window reads it

    var step: Step {
        flow.step
    }

    var displays: [DisplayInfo] {
        flow.displays
    }

    var selectedID: UInt32? {
        get { flow.selectedID }
        set { flow.selectedID = newValue }
    }

    var measureOnly: Bool {
        get { flow.measureOnly }
        set { flow.measureOnly = newValue }
    }

    var metric: WhiteErrorMetric {
        get { flow.metric }
        set {
            flow.metric = newValue
            UserDefaults.standard.set(newValue.rawValue, forKey: "metric")
        }
    }

    /// Who should see the result as D65. Anything but CIE 1931 2° needs the display's primary spectra.
    var viewer: Observer {
        get { flow.viewer }
        set {
            flow.viewer = newValue
            UserDefaults.standard.set(newValue.rawValue, forKey: "viewer")
        }
    }

    var comparing: Bool {
        get { flow.comparing }
        set { flow.comparing = newValue }
    }

    var monitorSettings: [String: UInt16] {
        flow.monitorSettings
    }

    var probe: ProbeIdentity? {
        flow.probe
    }

    var notice: String? {
        flow.notice
    }

    var waitingSince: Date? {
        flow.waitingSince
    }

    var placement: PlacementReading {
        flow.placement
    }

    var patchIndex: Int {
        flow.patchIndex
    }

    var phase: String {
        flow.phase
    }

    var passes: [CorrectionPass] {
        flow.passes
    }

    var verifyingPass: Int? {
        flow.verifyingPass
    }

    var record: ExperimentRecord? {
        flow.record
    }

    var summary: SessionSummary? {
        flow.summary
    }

    var saveError: String? {
        flow.saveError
    }

    var spectraError: String? {
        flow.spectraError
    }

    var selected: DisplayInfo? {
        flow.selected
    }

    var spectra: PrimarySpectra? {
        flow.spectra
    }

    var targetConfiguration: CalibrationConfiguration {
        flow.targetConfiguration
    }

    var whiteTarget: Chromaticity? {
        flow.whiteTarget
    }

    var patchCount: Int {
        flow.patchCount
    }

    var secondsRemaining: Int {
        flow.secondsRemaining
    }

    init(agent: AgentModel) {
        self.agent = agent
        let revision = Bundle.main.infoDictionary?["D65SoftwareRevision"] as? String ?? "unknown-app-build"
        let recordDirectory = agent.recordDirectory
        flow = SessionFlow(
            keeper: agent.core,
            platform: agent.platform,
            spectraStore: agent.spectraStore,
            softwareRevision: revision,
            log: UnifiedAgentLog(),
        ) {
            // The probe's port, the one `d65 serve` listens on unless told otherwise.
            try CalibrationService(port: 50_515, recordDirectory: recordDirectory, softwareRevision: revision)
        }
        // Remembered between sessions; CIEDE2000 and the probe's observer unless the user picks otherwise.
        flow.metric = WhiteErrorMetric(rawValue: UserDefaults.standard.string(forKey: "metric") ?? "") ?? .ciede2000
        flow.viewer = Observer(rawValue: UserDefaults.standard.string(forKey: "viewer") ?? "") ?? .cie1931TwoDegree
        flow.onCue = { cue in
            switch cue {
            case .bringToFront:
                NSApp.activate(ignoringOtherApps: true)

            case let .announce(text):
                Accessibility.announce(text)

            case let .placementStarted(displayID):
                SessionWindowPlacement.moveAway(from: displayID)
            }
        }
        republishFlowChanges()
        flow.reloadDisplays()
    }

    #if DEBUG
    /// Debug showcase only: put the window in a given step without a probe or a running engine.
    func showcase(
        step: Step,
        probe: ProbeIdentity?,
        placement: PlacementReading?,
        patchIndex: Int,
        record: ExperimentRecord?,
    ) {
        flow.showcase(step: step, probe: probe, placement: placement, patchIndex: patchIndex, record: record)
    }
    #endif

    func importSpectra(from url: URL) {
        flow.importSpectra(from: url)
    }

    func removeSpectra() {
        flow.removeSpectra()
    }

    func reloadDisplays() {
        flow.reloadDisplays()
    }

    func readMonitorSettings() {
        _ = flow.readMonitorSettings()
    }

    func continueFromPrepare() {
        flow.showsProgressOnPatches = agent.showsProgressOnPatches
        flow.continueFromPrepare()
    }

    func startNow() {
        _ = flow.startNow()
    }

    func back() {
        flow.back()
    }

    func tryAgain() {
        flow.tryAgain()
    }

    func keep() {
        flow.keep()
        close()
    }

    func discard() {
        flow.discard()
        close()
    }

    /// Window closing: cancel a run (the engine restores), drop any preview, release the probe.
    func close() {
        Task { await shutdown() }
        onClose?()
    }

    func shutdown() async {
        await flow.shutdown()
    }

    /// SwiftUI already tracks `flow` where a view reads it; this also tells anything subscribed to
    /// this object, so it behaves as it did when the session's state lived here.
    private func republishFlowChanges() {
        withObservationTracking {
            _ = flow.step
            _ = flow.displays
            _ = flow.selectedID
            _ = flow.measureOnly
            _ = flow.metric
            _ = flow.viewer
            _ = flow.monitorSettings
            _ = flow.probe
            _ = flow.notice
            _ = flow.waitingSince
            _ = flow.placement
            _ = flow.patchIndex
            _ = flow.phase
            _ = flow.passes
            _ = flow.verifyingPass
            _ = flow.record
            _ = flow.summary
            _ = flow.saveError
            _ = flow.spectraError
            _ = flow.comparing
            _ = flow.spectra
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.objectWillChange.send()
                self?.republishFlowChanges()
            }
        }
    }
}
