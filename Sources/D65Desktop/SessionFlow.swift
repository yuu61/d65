import D65Agent
import D65Calibration
import D65Core
import D65Display
import Foundation
import Observation

/// One calibration session as a desktop GUI shows it: Prepare → Connect → Place → Measure → Review.
///
/// It reduces `SessionEvent`s into what the session window shows (the engine record stays the
/// truth) and owns the hand-off with the correction agent, whose order matters for the display:
/// a held correction is released before the engine captures the table, a result is previewed only
/// when it can be kept, and a preview is dropped only after the engine has restored the display.
@MainActor
@Observable
public final class SessionFlow {
    public enum Step: Int, CaseIterable, Sendable {
        case prepare = 0
        case connect = 1
        case place = 2
        case measure = 3
        case review = 4

        public var title: String {
            ["Prepare", "Connect", "Place", "Measure", "Review"][rawValue]
        }
    }

    /// The step the session window shows.
    public internal(set) var step: Step = .prepare
    /// The online displays to choose from, external ones first. `reloadDisplays()` fills it.
    public private(set) var displays: [DisplayInfo] = []
    /// The display to calibrate, by its current ID. `reloadDisplays()` chooses the preferred display
    /// when this names none of them.
    public var selectedID: UInt32?
    /// Measure and report the white without correcting it.
    public var measureOnly = false
    /// How white error is scored for the gate, the target and the stopping rule.
    public var metric: WhiteErrorMetric = .ciede2000
    /// Who should see the result as D65. Anything but CIE 1931 2° needs the display's primary spectra.
    public var viewer: Observer = .cie1931TwoDegree
    /// The selected display's guarded monitor settings as `readMonitorSettings()` last read them.
    /// A setting that didn't answer is left out; with no DDC/CI it is empty.
    public private(set) var monitorSettings: [String: UInt16] = [:]
    /// The connected probe; nil while none is connected.
    public internal(set) var probe: ProbeIdentity?
    /// A problem to show on the current step, such as a listener that failed, a probe that was
    /// refused or a run that couldn't start. Nil when there is none.
    public internal(set) var notice: String?
    /// When the flow last began waiting for a probe, so the window can offer help after a while.
    public internal(set) var waitingSince: Date?
    /// The latest placement reading while the phone is being placed.
    public internal(set) var placement = PlacementReading(state: .waiting)
    /// The index of the patch being measured. It equals `patchCount` once correction passes begin.
    public internal(set) var patchIndex = 0
    /// The name of the patch being measured.
    public internal(set) var phase = ""
    /// The correction passes measured so far in this run.
    public internal(set) var passes: [CorrectionPass] = []
    /// The pass whose white is being measured right now, if one is.
    public internal(set) var verifyingPass: Int?
    /// The finished session's record, which Review shows.
    public internal(set) var record: ExperimentRecord?
    /// What that record means for the user, including whether the result can be kept.
    public internal(set) var summary: SessionSummary?
    /// Why the finished session's record couldn't be saved; nil when it was.
    public internal(set) var saveError: String?
    /// Why the last spectra import failed; nil when it succeeded.
    public internal(set) var spectraError: String?
    /// Show the original table while reviewing a result.
    public var comparing = false {
        didSet { compareChanged() }
    }

    /// Show progress at the bottom of the patches; read when the session starts listening.
    public var showsProgressOnPatches = true
    /// The most recent start, which finishes once the run has been handed to the engine (or not).
    public private(set) var lastStart: Task<Void, Never>?

    /// What the flow asks of the windowing system (see `SessionCue`). The platform shell sets it.
    @ObservationIgnored public var onCue: ((SessionCue) -> Void)?

    /// The imported primary spectra, per display. `importSpectra(from:)` and `removeSpectra()` write it.
    public let spectraStore: PrimarySpectraStore

    let keeper: any CorrectionKeeping
    let logger: any AgentLog
    @ObservationIgnored var autoStartArmed = true
    /// Bumped when the spectra store changes, which `spectra` depends on.
    var spectraRevision = 0

    private let platform: any AgentPlatform
    private let softwareRevision: String
    private let makeService: @MainActor () throws -> any CalibrationSessionHost
    @ObservationIgnored private var service: (any CalibrationSessionHost)?
    /// Set while the agent hands the display over; cleared once the run starts.
    @ObservationIgnored private var calibrationStart: Task<Void, Never>?

    /// `makeService` builds the platform's probe host; it is called once, when the user continues
    /// from Prepare, so the app doesn't listen on the network until then.
    public init(
        keeper: any CorrectionKeeping,
        platform: any AgentPlatform,
        spectraStore: PrimarySpectraStore,
        softwareRevision: String,
        log: any AgentLog = SilentAgentLog(),
        makeService: @escaping @MainActor () throws -> any CalibrationSessionHost,
    ) {
        self.keeper = keeper
        self.platform = platform
        self.spectraStore = spectraStore
        self.softwareRevision = softwareRevision
        logger = log
        self.makeService = makeService
    }

    nonisolated private static func readableSettings(_ reading: MonitorReading) -> [String: UInt16] {
        guard case let .values(values) = reading else {
            return [:]
        }
        return values.compactMapValues { $0 }
    }

    /// Screenshots only: put the flow in a given step without a probe or a running engine.
    public func showcase(
        step: Step,
        probe: ProbeIdentity? = nil,
        placement: PlacementReading? = nil,
        patchIndex: Int = 0,
        record: ExperimentRecord? = nil,
    ) {
        self.step = step
        self.probe = probe
        if let placement {
            self.placement = placement
        }
        self.patchIndex = patchIndex
        phase = CalibrationPatch.sequence[min(patchIndex, patchCount - 1)].name
        self.record = record
        summary = record.map(SessionSummary.init)
    }

    // MARK: Displays

    /// List the online displays again, choose the preferred one when the selection has gone, and
    /// read the selected display's monitor settings.
    public func reloadDisplays() {
        displays = platform.onlineDisplays().sorted { !$0.isBuiltin && $1.isBuiltin }
        if selected == nil {
            selectedID = DisplayInfo.preferred(in: displays)?.id
        }
        readMonitorSettings()
    }

    /// Read the selected display's guarded settings for Prepare. The returned task finishes once
    /// they are in.
    @discardableResult
    public func readMonitorSettings() -> Task<Void, Never>? {
        guard let id = selectedID else {
            monitorSettings = [:]
            return nil
        }
        let agentPlatform = platform
        return Task.detached(priority: .userInitiated) { [weak self] in
            let settings = Self.readableSettings(agentPlatform.monitorReading(displayID: id))
            await self?.applyMonitorSettings(settings, for: id)
        }
    }

    // MARK: Steps

    /// Leave Prepare. The first time, this creates the probe host and starts listening; if that
    /// fails the flow stays on Prepare with a `notice`. It goes on to Place when a probe is
    /// already connected, and to Connect otherwise.
    public func continueFromPrepare() {
        notice = nil
        if service == nil {
            do {
                let created = try makeService()
                created.onEvent = { [weak self] event in self?.handle(event) }
                created.start()
                service = created
                logger.log(.info, .session, "calibration service starting (revision \(softwareRevision))")
            } catch {
                notice = "D65 can’t listen on the local network: \(error.localizedDescription)"
                logger.log(.error, .network, "couldn’t create the listener: \(String(describing: error))")
                return
            }
        }
        service?.showsProgressOnPatches = showsProgressOnPatches
        if probe != nil {
            enterPlacement()
        } else {
            step = .connect
            waitingSince = Date()
        }
    }

    /// Start measuring once the agent has handed the display over. Returns that hand-off.
    @discardableResult
    public func startNow() -> Task<Void, Never>? {
        guard placement.alignment?.blocksColourSampling != true else {
            notice = "Finish TrueDepth alignment on the iPhone first."
            return nil
        }
        guard step == .place, let display = selected, let service else {
            return nil
        }
        patchIndex = 0
        passes = []
        verifyingPass = nil
        record = nil
        summary = nil
        saveError = nil
        phase = CalibrationPatch.sequence[0].name
        step = .measure
        let configuration = targetConfiguration
        logger.log(.notice, .session, """
        session starting on \(display.name): \(configuration.mode.rawValue), \
        \(configuration.metric.label), viewer \(viewer.rawValue)
        """)
        let correctionKeeper = keeper
        let start = Task { [weak self] in
            await correctionKeeper.prepareForCalibration(identity: display.identity)
            guard let self, !Task.isCancelled, step == .measure else {
                return
            }
            calibrationStart = nil
            service.run(configuration: targetConfiguration, displayID: display.id)
        }
        calibrationStart = start
        lastStart = start
        return start
    }

    /// The window's Back or Cancel. Connect and Place return to Prepare, ending any placement.
    /// Measure cancels the session: a run that hasn't started yet is dropped and the flow returns to
    /// Place; a running one is cancelled, and Review follows once the engine has finished restoring.
    /// Prepare and Review ignore it.
    public func back() {
        switch step {
        case .connect:
            step = .prepare

        case .place:
            service?.endPlacement(closeOverlay: true, announceCancellation: true)
            step = .prepare

        case .measure:
            logger.log(.notice, .session, "session cancelled from the window")
            if let calibrationStart {
                calibrationStart.cancel()
                self.calibrationStart = nil
                keeper.finishCalibration()
                step = .place
            } else {
                service?.cancelRun()
            }

        default:
            break
        }
    }

    /// From Review: drop the result and place the phone again, or wait for a probe when none is
    /// connected.
    public func tryAgain() {
        keeper.finishCalibration()
        if probe != nil {
            enterPlacement()
        } else {
            step = .connect
            waitingSince = Date()
        }
    }

    /// Keep the reviewed result. The shell then closes the window, which shuts the flow down.
    public func keep() {
        if let record {
            keeper.keep(record)
        }
    }

    /// Discard the reviewed result. The shell then closes the window.
    public func discard() {
        keeper.finishCalibration()
    }

    /// Window closing: cancel a run (the engine restores), drop any preview, release the probe.
    public func shutdown() async {
        calibrationStart?.cancel()
        calibrationStart = nil
        let stopping = service
        service = nil
        if stopping != nil {
            logger.log(.info, .session, "calibration service stopping")
        }
        comparing = false
        step = .prepare
        probe = nil
        record = nil
        summary = nil
        notice = nil
        await stopping?.stop()
        // After the engine has restored: drop an undecided preview, give the display back its stored correction.
        keeper.finishCalibration()
    }

    func enterPlacement() {
        guard let display = selected else {
            step = .prepare
            return
        }
        autoStartArmed = true
        placement = PlacementReading(state: .waiting)
        step = .place
        service?.beginPlacement(displayID: display.id)
        onCue?(.placementStarted(displayID: display.id))
    }

    private func applyMonitorSettings(_ settings: [String: UInt16], for id: UInt32) {
        if selectedID == id {
            monitorSettings = settings
        }
    }

    private func compareChanged() {
        guard step == .review, let identity = record?.display.identity else {
            return
        }
        keeper.compare(original: comparing, identity: identity)
    }
}
