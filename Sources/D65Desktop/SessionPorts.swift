import D65Agent
import D65Calibration
import D65Host

/// What the session flow needs from the correction agent: the hand-off around one session.
@MainActor
public protocol CorrectionKeeping: AnyObject {
    /// Release any held correction on the display and keep hardware controls off the bus.
    func prepareForCalibration(identity: String) async
    /// Put a session's result on the display while the user reviews it.
    func preview(_ record: ExperimentRecord)
    /// Store a session's result and keep holding it.
    func keep(_ record: ExperimentRecord)
    /// Drop any preview and give the display back its stored correction.
    @discardableResult
    func finishCalibration() -> Task<Void, Never>
    /// Show the original table while comparing.
    func compare(original: Bool, identity: String)
}

/// The probe host as the session flow drives it. `CalibrationService` is the real one; each desktop
/// runtime builds it with its own listener and patch window.
@MainActor
public protocol CalibrationSessionHost: AnyObject {
    var onEvent: ((SessionEvent) -> Void)? { get set }
    var showsProgressOnPatches: Bool { get set }

    func start()
    /// Cancel any run, wait for the engine to restore the display, and stop listening.
    func stop() async
    func beginPlacement(displayID: UInt32)
    func endPlacement(closeOverlay: Bool, announceCancellation: Bool)
    func run(configuration: CalibrationConfiguration, displayID: UInt32)
    func cancelRun()
}

/// Something the session wants from the windowing system, which only the platform shell can do.
public enum SessionCue: Equatable, Sendable {
    /// Bring the app forward: a result is ready, or the user cancelled on the patch window.
    case bringToFront
    /// Say this to assistive technology.
    case announce(String)
    /// Placement began on this display; keep the session window off it.
    case placementStarted(displayID: UInt32)
}

extension CorrectionAgent: CorrectionKeeping {}

extension CalibrationService: CalibrationSessionHost {}
