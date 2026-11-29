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
@MainActor @Observable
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

    public private(set) var step: Step = .prepare
    public private(set) var displays: [DisplayInfo] = []
    public var selectedID: UInt32?
    public var measureOnly = false
    public var metric: WhiteErrorMetric = .ciede2000
    /// Who should see the result as D65. Anything but CIE 1931 2° needs the display's primary spectra.
    public var viewer: Observer = .cie1931TwoDegree
    public private(set) var monitorSettings: [String: UInt16] = [:]
    public private(set) var probe: ProbeIdentity?
    public private(set) var notice: String?
    public private(set) var waitingSince: Date?
    public private(set) var placement = PlacementReading(state: .waiting)
    public private(set) var patchIndex = 0
    public private(set) var phase = ""
    public private(set) var passes: [CorrectionPass] = []
    public private(set) var verifyingPass: Int?
    public private(set) var record: ExperimentRecord?
    public private(set) var summary: SessionSummary?
    public private(set) var saveError: String?
    public private(set) var spectraError: String?
    /// Show the original table while reviewing a result.
    public var comparing = false {
        didSet { compareChanged() }
    }

    /// Show progress at the bottom of the patches; read when the session starts listening.
    public var showsProgressOnPatches = true
    /// The most recent start, which finishes once the run has been handed to the engine (or not).
    public private(set) var lastStart: Task<Void, Never>?

    @ObservationIgnored public var onCue: ((SessionCue) -> Void)?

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

    public var selected: DisplayInfo? {
        displays.first { $0.id == selectedID }
    }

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

    public var whiteTarget: Chromaticity? {
        try? targetConfiguration.whiteTarget()
    }

    public var patchCount: Int {
        CalibrationPatch.sequence.count
    }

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

    public func importSpectra(from url: URL) {
        guard let display = selected else {
            return
        }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let spectra = try PrimarySpectra(csv: text, source: url.lastPathComponent)
            _ = try ObserverTransform.primaryMatrix(spectra, observer: .cie1931TwoDegree)
            try spectraStore.save(spectra, for: display.identity)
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

    public func removeSpectra() {
        guard let display = selected else {
            return
        }
        try? spectraStore.remove(for: display.identity)
        spectraRevision += 1
    }

    // MARK: Displays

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
        let platform = platform
        return Task.detached(priority: .userInitiated) { [weak self] in
            let settings = Self.readableSettings(platform.monitorReading(displayID: id))
            await self?.applyMonitorSettings(settings, for: id)
        }
    }

    // MARK: Steps

    public func continueFromPrepare() {
        notice = nil
        if service == nil {
            do {
                let service = try makeService()
                service.onEvent = { [weak self] event in self?.handle(event) }
                service.start()
                self.service = service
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
        let keeper = keeper
        let start = Task { [weak self] in
            await keeper.prepareForCalibration(identity: display.identity)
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
        let service = service
        self.service = nil
        if service != nil {
            logger.log(.info, .session, "calibration service stopping")
        }
        comparing = false
        step = .prepare
        probe = nil
        record = nil
        summary = nil
        notice = nil
        await service?.stop()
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
            let summary = SessionSummary(record: record)
            self.summary = summary
            if summary.canKeep {
                keeper.preview(record)
            } else {
                keeper.finishCalibration()
            }
            step = .review
            onCue?(.bringToFront)
            onCue?(.announce(summary.title))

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
