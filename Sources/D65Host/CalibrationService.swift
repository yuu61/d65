import D65Calibration
import D65Link
import Foundation

/// What `CalibrationService` reports to its client through `onEvent`, on the main actor.
public enum SessionEvent {
    /// The listener is up; a probe can connect.
    case listening
    /// The listener couldn't start or has failed. The text says why, for the user.
    case listenerFailed(String)
    /// A probe completed the handshake and now holds the connection.
    case probeConnected(ProbeIdentity)
    /// The connected probe's connection closed. A run in progress is cancelled and still ends
    /// with `finished`.
    case probeDisconnected
    /// A probe was refused; the reason has also been sent to the phone.
    case probeRejected(String)
    /// The latest placement reading. It arrives when placement begins, with each preview sample or
    /// alignment reading from the probe, and four times a second regardless.
    case placement(PlacementReading)
    /// Space on the overlay. The client decides what it means in its current step.
    case startRequested
    /// Esc on the overlay. The service has already cancelled the run or ended the placement.
    case cancelRequested
    /// The engine's progress through a run.
    case progress(CalibrationProgress)
    /// A run ended, whatever its outcome. The record says whether the display was restored;
    /// `saveError` is set when the record couldn't be written.
    case finished(ExperimentRecord, saveError: String?)
    /// The run could not start (display gone, engine busy). Nothing was changed.
    case runFailed(String)
}

/// Network host for one probe at a time. The connection outlives a session so a retry needs no
/// trip back to the phone; the engine only runs when the client asks, after placement.
@MainActor
public final class CalibrationService {
    /// Receives every `SessionEvent`. Set it before `start()`.
    public var onEvent: ((SessionEvent) -> Void)?
    /// Whether the patch window shows the run's progress along its bottom edge. Read when a run starts.
    public var showsProgressOnPatches = true
    /// The probe that completed the handshake, nil when there is none. If it disconnects during a
    /// run, it stays set until that run has ended.
    public internal(set) var probeIdentity: ProbeIdentity?

    var connection: (any ProbeConnection)?
    var lease = ProbeConnectionLease()
    var buffer = Data()
    var probe: NetworkProbe?
    private(set) var task: Task<Void, Never>?
    private(set) var placementID: UUID?
    var placement = PlacementMonitor()
    var alignment = DepthAlignmentFeedback()

    private let listener: any ProbeListener
    private let platform: HostPlatform
    private let recordDirectory: URL
    private let revision: String
    private let engine = CalibrationEngine()
    private var presenter: (any HostOverlay)?
    private var placementTimer: Timer?

    /// True from `run` until the engine has finished, restoration included.
    public var isRunning: Bool {
        task != nil
    }

    /// True from `beginPlacement` until placement ends, which a starting run also does.
    public var isPlacing: Bool {
        placementID != nil
    }

    /// A host over one platform's listener, patch window and displays. Each session's record is
    /// written to `recordDirectory` with `softwareRevision` in it. Nothing listens until `start()`.
    public init(listener: any ProbeListener, platform: HostPlatform, recordDirectory: URL, softwareRevision: String) {
        self.listener = listener
        self.platform = platform
        self.recordDirectory = recordDirectory
        revision = softwareRevision
    }

    static func hint(for state: PlacementState) -> String {
        switch state {
        case .waiting:
            "Press the front of the iPhone flat against the outline"

        case .tooDark:
            "Too dark — the sensor must sit inside the outline"

        case .moving:
            "Hold the phone still"

        case .settling:
            "Hold still…"

        case .settled:
            "Starting"
        }
    }

    /// Start listening for a probe. `listening` or `listenerFailed` follows through `onEvent`.
    public func start() {
        listener.start(
            onReady: { [weak self] in self?.onEvent?(.listening) },
            onFailure: { [weak self] text in self?.onEvent?(.listenerFailed(text)) },
            onConnection: { [weak self] connection in self?.accept(connection) },
        )
    }

    /// Cancels any run, waits for the engine's restoration, then releases the probe.
    public func stop() async {
        endPlacement()
        listener.cancel()
        task?.cancel()
        await task?.value
        if let probe {
            await probe.sendFinal(.sessionEnded(sessionID: UUID()))
        }
        connection?.cancel()
        probe?.connected = false
        connection = nil
        probe = nil
        probeIdentity = nil
        presenter?.close()
        presenter = nil
    }

    // MARK: Placement

    /// Show the placement patch on `displayID` and stream preview readings until a run starts.
    public func beginPlacement(displayID: UInt32) {
        guard let probe, task == nil, let overlay = presenter(for: displayID) else {
            return
        }
        let id = UUID()
        placementID = id
        placement = PlacementMonitor()
        alignment.reset()
        overlay.showPlacement(probeModel: probe.identity.model, hint: Self.hint(for: .waiting))
        probe.send(.placementRequest(sessionID: id))
        placementTimer?.invalidate()
        placementTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.placementID != nil else {
                    return
                }
                self.report(self.placement.tick(at: Date()))
            }
        }
        onEvent?(.placement(PlacementReading(state: .waiting)))
    }

    /// Stop the placement preview and tell the probe it is over. `closeOverlay` takes the patch
    /// window down unless a run is using it; `announceCancellation` also tells the phone that the
    /// placement was cancelled and nothing was applied.
    public func endPlacement(closeOverlay: Bool = true, announceCancellation: Bool = false) {
        placementTimer?.invalidate()
        placementTimer = nil
        if let id = placementID {
            probe?.send(.placementEnd(sessionID: id))
            if announceCancellation {
                probe?.send(.failure(
                    code: LinkFailure.cancelled.rawValue,
                    message: "Placement cancelled. No correction was applied.",
                ))
            }
        }
        placementID = nil
        alignment.reset()
        if closeOverlay, task == nil {
            presenter?.close()
        }
    }

    // MARK: Runs

    /// Start a run on `displayID` with the connected probe, ending any placement. It returns at
    /// once: the result arrives as `finished`, or as `runFailed` when the run couldn't start (no
    /// probe, a run in progress, the display gone, or depth alignment still active on the phone).
    public func run(configuration: CalibrationConfiguration, displayID: UInt32) {
        guard !alignment.blocksColourSampling else {
            onEvent?(.runFailed("Finish TrueDepth alignment on the iPhone before starting colour measurement."))
            return
        }
        guard let probe, let candidate = connection, task == nil else {
            onEvent?(.runFailed(probe == nil ? "No probe is connected." : "A session is already running."))
            return
        }
        endPlacement(closeOverlay: false)
        let selected: any CalibrationDisplay
        do { selected = try platform.makeDisplay(displayID) } catch {
            presenter?.close()
            onEvent?(.runFailed("The display is no longer available."))
            return
        }
        guard let overlay = presenter(for: displayID) else {
            onEvent?(.runFailed("The display is no longer available."))
            return
        }
        overlay.showsProgress = showsProgressOnPatches

        forwardProgress(to: overlay, probe: probe)

        task = Task { @MainActor [self] in
            defer {
                task = nil
                if connection == nil {
                    releaseProbe(candidate)
                }
            }
            await perform(configuration, on: selected, probe: probe, overlay: overlay)
        }
    }

    /// Cancel the run in progress, if there is one. The engine restores the display and the run
    /// still ends with `finished`, its outcome cancelled.
    public func cancelRun() {
        task?.cancel()
    }

    func report(_ input: PlacementReading) {
        var reading = input
        reading.alignment = alignment.visible(at: Date())
        if alignment.blocksColourSampling {
            reading.state = .moving
            reading.steadyFraction = 0
        }
        let hint = reading.alignment.map { depth in
            depth.summary + "\n" + (depth.blocksColourSampling
                ? "Finish depth alignment on the iPhone before measuring"
                : Self.hint(for: reading.state))
        } ?? Self.hint(for: reading.state)
        presenter?.setHint(hint)
        onEvent?(.placement(reading))
    }

    /// Pass the engine's progress on to the client, and show it on the patch window and the phone.
    private func forwardProgress(to overlay: any HostOverlay, probe: NetworkProbe) {
        engine.onProgress = { [weak self, weak overlay] progress in
            self?.onEvent?(.progress(progress))
            switch progress {
            case let .patch(index, total, patch):
                overlay?.setProgress(
                    "Measuring \(patch.name) · \(index + 1) of \(total)",
                    fraction: Double(index) / Double(total),
                )
                probe.send(.progress(phase: patch.name, fraction: Double(index) / Double(total)))

            case let .verifying(pass):
                overlay?.setProgress("Verifying white · pass \(pass)", fraction: nil)
                probe.send(.progress(phase: "pass \(pass)", fraction: 1))

            default:
                break
            }
        }
    }

    /// What a run's task does: the engine's run, restoration included, then the outcome to the
    /// phone and the client. An engine error closes the patch window and ends as `runFailed`.
    private func perform(
        _ configuration: CalibrationConfiguration,
        on display: any CalibrationDisplay,
        probe: NetworkProbe,
        overlay: any HostOverlay,
    ) async {
        var finished: ExperimentRecord?
        var saveError: String?
        do {
            finished = try await engine.run(
                configuration: configuration,
                boundaries: .init(
                    display: display,
                    probe: probe,
                    presenter: overlay,
                    clock: SystemCalibrationClock(),
                ),
                recorder: JSONExperimentRecorder(directory: recordDirectory),
                softwareRevision: revision,
            )
        } catch let error as RecordSaveError {
            finished = error.record
            saveError = error.underlying
        } catch {
            overlay.close()
            onEvent?(.runFailed(String(describing: error)))
            return
        }
        guard let record = finished else {
            return
        }
        probe.send(ProbeCompletionMessage.make(for: record))
        probe.send(.sessionEnded(sessionID: record.id))
        onEvent?(.finished(record, saveError: saveError))
    }

    private func presenter(for displayID: UInt32) -> (any HostOverlay)? {
        if let presenter, presenter.displayID == displayID {
            return presenter
        }
        presenter?.close()
        guard let created = platform.makeOverlay(displayID) else {
            return nil
        }
        created.onCancel = { [weak self] in
            guard let self else {
                return
            }
            if task != nil {
                cancelRun()
            } else {
                endPlacement(announceCancellation: true)
            }
            onEvent?(.cancelRequested)
        }
        created.onStartNow = { [weak self] in self?.onEvent?(.startRequested) }
        presenter = created
        return created
    }
}
