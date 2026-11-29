import D65Agent
import D65Calibration
import D65Core
import D65Display
import D65Host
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
    public private(set) var step: Step = .prepare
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
    public private(set) var probe: ProbeIdentity?
    /// A problem to show on the current step, such as a listener that failed, a probe that was
    /// refused or a run that couldn't start. Nil when there is none.
    public private(set) var notice: String?
    /// When the flow last began waiting for a probe, so the window can offer help after a while.
    public private(set) var waitingSince: Date?
    /// The latest placement reading while the phone is being placed.
    public private(set) var placement = PlacementReading(state: .waiting)
    /// The index of the patch being measured. It equals `patchCount` once correction passes begin.
    public private(set) var patchIndex = 0
    /// The name of the patch being measured.
    public private(set) var phase = ""
    /// The correction passes measured so far in this run.
    public private(set) var passes: [CorrectionPass] = []
    /// The pass whose white is being measured right now, if one is.
    public private(set) var verifyingPass: Int?
    /// The finished session's record, which Review shows.
    public private(set) var record: ExperimentRecord?
    /// What that record means for the user, including whether the result can be kept.
    public private(set) var summary: SessionSummary?
    /// Why the finished session's record couldn't be saved; nil when it was.
    public private(set) var saveError: String?
    /// Why the last spectra import failed; nil when it succeeded.
    public private(set) var spectraError: String?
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

    private let keeper: any CorrectionKeeping
    private let platform: any AgentPlatform
    private let logger: any AgentLog
    private let softwareRevision: String
    private let makeService: @MainActor () throws -> any CalibrationSessionHost
    @ObservationIgnored private var service: (any CalibrationSessionHost)?
    @ObservationIgnored private var autoStartArmed = true
    /// Set while the agent hands the display over; cleared once the run starts.
    @ObservationIgnored private var calibrationStart: Task<Void, Never>?
    /// Bumped when the spectra store changes, which `spectra` depends on.
    private var spectraRevision = 0

    // MARK: Target

    /// The display `selectedID` names, when it is online.
    public var selected: DisplayInfo? {
        displays.first { $0.id == selectedID }
    }

    /// The selected display's imported primary spectra, if it has any.
    public var spectra: PrimarySpectra? {
        _ = spectraRevision
        guard let selected else {
            return nil
        }
        return spectraStore.spectra(for: selected.identity)
    }

    /// The white this session will steer to, or why it can't.
    public var targetConfiguration: CalibrationConfiguration {
        var configuration = CalibrationConfiguration(mode: measureOnly ? .measureOnly : .calibrate)
        configuration.metric = metric
        if viewer != configuration.observer {
            configuration.viewerObserver = viewer
            configuration.primarySpectra = spectra
        }
        return configuration
    }

    /// The white the session will steer to, in the probe's observer. Nil when the chosen viewer
    /// can't be served: the display has no usable primary spectra.
    public var whiteTarget: Chromaticity? {
        try? targetConfiguration.whiteTarget()
    }

    /// How many patches a session measures before any correction pass.
    public var patchCount: Int {
        CalibrationPatch.sequence.count
    }

    /// A rough estimate of the seconds left in Measure: the patches still to come, plus two more
    /// measurements when correcting.
    public var secondsRemaining: Int {
        let config = CalibrationConfiguration(mode: .calibrate)
        let per = config.settlingSeconds + config.samplingSeconds
        return Int((Double(patchCount - patchIndex) * per + (measureOnly ? 0 : 2 * per)).rounded())
    }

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

    /// Import the selected display's primary spectra from a CSV file and store them. A file that
    /// can't be read or used sets `spectraError` instead.
    public func importSpectra(from url: URL) {
        guard let display = selected else {
            return
        }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let imported = try PrimarySpectra(csv: text, source: url.lastPathComponent)
            _ = try ObserverTransform.primaryMatrix(imported, observer: .cie1931TwoDegree)
            try spectraStore.save(imported, for: display.identity)
            spectraError = nil
            logger.log(.notice, .store, "imported primary spectra for \(display.name)")
        } catch let error as PrimarySpectra.ImportError {
            spectraError = error.description
        } catch is ObserverTransform.TransformError {
            spectraError = "The three primaries are too similar to tell apart; check the file's columns."
        } catch {
            spectraError = "Couldn’t read \(url.lastPathComponent): \(error.localizedDescription)"
        }
        if let spectraError {
            logger.log(.error, .store, "primary spectra import failed: \(spectraError)")
        }
        spectraRevision += 1
    }

    /// Forget the selected display's primary spectra.
    public func removeSpectra() {
        guard let display = selected else {
            return
        }
        try? spectraStore.remove(for: display.identity)
        spectraRevision += 1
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

    private func applyMonitorSettings(_ settings: [String: UInt16], for id: UInt32) {
        if selectedID == id {
            monitorSettings = settings
        }
    }

    private func enterPlacement() {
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

    private func compareChanged() {
        guard step == .review, let identity = record?.display.identity else {
            return
        }
        keeper.compare(original: comparing, identity: identity)
    }

    // MARK: Events

    private func handle(_ event: SessionEvent) {
        log(event)
        switch event {
        case .listening:
            break

        case let .listenerFailed(text):
            notice = text

        case let .probeConnected(identity):
            probe = identity
            notice = nil
            if step == .connect {
                enterPlacement()
            }

        case .probeDisconnected:
            probe = nil
            if step == .place {
                step = .connect
                waitingSince = Date()
            }
            if step == .connect {
                waitingSince = Date()
            }

        case let .probeRejected(text):
            notice = text

        case let .placement(reading):
            placement = reading
            if reading.state == .settled, autoStartArmed, step == .place {
                autoStartArmed = false
                startNow()
            }

        case .startRequested:
            if step == .place {
                startNow()
            }

        case .cancelRequested:
            if step == .place {
                step = .prepare
                onCue?(.bringToFront)
            }

        case let .progress(progress):
            switch progress {
            case let .patch(index, _, patch):
                patchIndex = index
                phase = patch.name
                onCue?(.announce("Measuring \(patch.name), \(index + 1) of \(patchCount)"))

            case .applying:
                patchIndex = patchCount

            case let .verifying(pass):
                verifyingPass = pass

            case let .passMeasured(pass):
                passes.append(pass)
                verifyingPass = nil

            case .restoring:
                break
            }

        case let .finished(record, saveError):
            self.record = record
            self.saveError = saveError
            let verdict = SessionSummary(record: record)
            summary = verdict
            if verdict.canKeep {
                keeper.preview(record)
            } else {
                keeper.finishCalibration()
            }
            step = .review
            onCue?(.bringToFront)
            onCue?(.announce(verdict.title))

        case let .runFailed(text):
            keeper.finishCalibration()
            notice = text
            step = probe == nil ? .connect : .prepare
        }
    }

    /// One log line per session event, at the level its consequence deserves.
    private func log(_ event: SessionEvent) {
        switch event {
        case .listening:
            logger.log(.notice, .network, "listening on port 50515, advertising _d65._tcp")

        case let .listenerFailed(text):
            logger.log(.error, .network, "listener failed: \(text)")

        case let .probeConnected(identity):
            logger.log(.notice, .network, "probe connected: \(identity.model), build \(identity.build)")

        case .probeDisconnected:
            logger.log(.notice, .network, "probe disconnected")

        case let .probeRejected(text):
            logger.log(.notice, .network, "probe refused: \(text)")

        case let .placement(reading):
            logger.log(.debug, .session, "placement \(reading.state.rawValue)")

        case .startRequested:
            logger.log(.info, .session, "start requested on the patch window")

        case .cancelRequested:
            logger.log(.info, .session, "cancel requested on the patch window")

        case let .progress(progress):
            switch progress {
            case let .patch(index, total, patch):
                logger.log(.debug, .session, "patch \(index + 1)/\(total): \(patch.name)")

            case let .applying(pass, gains):
                logger.log(.info, .session, "applying pass \(pass): R \(gains.r) G \(gains.g) B \(gains.b)")

            case let .verifying(pass):
                logger.log(.debug, .session, "verifying pass \(pass)")

            case let .passMeasured(pass):
                logger.log(.info, .session, "pass \(pass.number) measured: ΔE \(String(format: "%.3f", pass.deltaE))")

            case .restoring:
                logger.log(.info, .session, "restoring the display")
            }

        case let .finished(record, saveError):
            let baseline = record.baselineDeltaE.map { String(format: "%.3f", $0) } ?? "–"
            let best = record.bestDeltaE.map { String(format: "%.3f", $0) } ?? "–"
            logger.log(.notice, .session, """
            session \(record.id.uuidString) on \(record.display.name) \
            \(record.outcome.rawValue): ΔE \(baseline) → \(best), \
            \(record.passes.count) pass(es); \(record.terminationReason)
            """)
            for failure in record.restorationErrors {
                logger.log(.fault, .session, "display not restored after session: \(failure)")
            }
            if let saveError {
                logger.log(.error, .store, "couldn’t save the session record: \(saveError)")
            }

        case let .runFailed(text):
            logger.log(.error, .session, "run failed to start: \(text)")
        }
    }
}
