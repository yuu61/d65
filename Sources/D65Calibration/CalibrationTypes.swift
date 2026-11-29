import D65Core
import D65Display
import D65Measurement
import Foundation

public enum CalibrationState: String, Codable, Sendable {
    case idle = "idle"
    case measuring = "measuring"
    case applying = "applying"
    case verifying = "verifying"
    case restoring = "restoring"
    case finished = "finished"
}

public enum CalibrationOutcome: String, Codable, Sendable {
    case measured = "measured"
    case confirmed = "confirmed"
    case converged = "converged"
    case rejected = "rejected"
    case stoppedImproving = "stoppedImproving"
    case exhausted = "exhausted"
    case cancelled = "cancelled"
    case failed = "failed"
}

public enum CalibrationMode: String, Codable, Sendable {
    case measureOnly = "measureOnly"
    case calibrate = "calibrate"
    case gammaTest = "gammaTest"
    case ddcTest = "ddcTest"
    case brightnessTest = "brightnessTest"
    case effectTest = "effectTest"
}

public struct DisplayContext: Codable, Hashable, Sendable {
    public let identity: String
    public let name: String
    public let displayID: UInt32
    public let width: Int
    public let height: Int
    public let refreshRate: Double
    /// Unknown output range/chroma stays unknown; do not invent an SDR/RGB mode.
    public var mode: DisplayModeKey?
    public var monitorSettings: [String: UInt16]

    public init(
        identity: String,
        name: String,
        displayID: UInt32,
        width: Int,
        height: Int,
        refreshRate: Double,
        mode: DisplayModeKey? = nil,
        monitorSettings: [String: UInt16] = [:],
    ) {
        self.identity = identity
        self.name = name
        self.displayID = displayID
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.mode = mode
        self.monitorSettings = monitorSettings
    }
}

public struct ProbeIdentity: Codable, Hashable, Sendable {
    public let model: String
    public let build: String

    public init(model: String, build: String) {
        self.model = model
        self.build = build
    }
}

public struct CalibrationPatch: Codable, Hashable, Sendable {
    public static let white = Self("white", 1, 1, 1)
    public static let sequence: [Self] = [
        .init("black", 0, 0, 0), .white, .init("red", 1, 0, 0), .init("green", 0, 1, 0),
        .init("blue", 0, 0, 1), .init("yellow", 1, 1, 0), .init("cyan", 0, 1, 1),
        .init("magenta", 1, 0, 1), .init("grey20", 0.2, 0.2, 0.2),
        .init("grey40", 0.4, 0.4, 0.4), .init("grey60", 0.6, 0.6, 0.6), .init("grey80", 0.8, 0.8, 0.8),
    ]

    public let name: String
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(_ name: String, _ red: Double, _ green: Double, _ blue: Double) {
        self.name = name
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// Live progress for a UI. Emitted on the main actor while the engine runs.
public enum CalibrationProgress: Sendable {
    case patch(index: Int, count: Int, patch: CalibrationPatch)
    case applying(pass: Int, gains: RGBGains)
    case verifying(pass: Int)
    case passMeasured(CorrectionPass)
    case restoring
}

/// Why a session failed, in a form a UI can explain without parsing `terminationReason`.
public enum CalibrationFailure: String, Codable, Sendable {
    case disconnected = "disconnected"
    case displayChanged = "displayChanged"
    case invalidMeasurement = "invalidMeasurement"
    case insufficientSamples = "insufficientSamples"
    case noConsensus = "noConsensus"
    case invalidConfiguration = "invalidConfiguration"
    case outputFailed = "outputFailed"
    case controlFailed = "controlFailed"
    case restorationFailed = "restorationFailed"
    case other = "other"
}

/// The session finished and the display was restored, but its record could not be written.
public struct RecordSaveError: Error {
    public let record: ExperimentRecord
    public let underlying: String
}

public enum CalibrationError: Error, Equatable {
    case busy, disconnected, invalidConfiguration, invalidMeasurement, displayChanged
    case controlUnavailable(UInt8)
    case writeFailed(UInt8)
    case restorationUnverified(UInt8)
}

/// The time source for a session and for the agent's waits, injected so tests don't wait for real.
@MainActor
public protocol CalibrationClock {
    /// The current time. It stamps the record, each measurement request and each write.
    var now: Date { get }

    /// Wait for `seconds`. The engine sleeps through each patch's settling and sampling this way.
    func sleep(seconds: Double) async throws
}

@MainActor
public struct SystemCalibrationClock: CalibrationClock {
    public var now: Date {
        Date()
    }

    public init() {
        // Stateless: it reads the system clock.
    }

    public func sleep(seconds: Double) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }
}

/// The colour sensor as the engine uses it: one sampling window per patch, opened and closed by the engine.
@MainActor
public protocol CalibrationProbe {
    /// The device's model and build, saved in the record.
    var identity: ProbeIdentity { get }
    /// Coordinate system supplied by this source; target selection never converts its XYZ.
    var observer: Observer { get }

    /// Open the sampling window for `request`. Samples collected from now on belong to it.
    func start(_ request: MeasurementRequest) throws
    /// Close the window for `request` and return its samples. Throws when the probe has gone or
    /// `request` isn't the open window.
    func finish(_ request: MeasurementRequest) throws -> [TaggedMeasurement]
    /// Abandon any open window and return what it had collected. The engine also calls this at the
    /// end of every run, when no window is open.
    @discardableResult
    func stop() -> [TaggedMeasurement]
}

/// The full-screen colour the probe reads, on the display being measured.
@MainActor
public protocol PatchPresenter {
    /// Returns after the selected screen has presented the patch.
    func show(_ patch: CalibrationPatch) async throws
    /// Take the patch off the screen. The engine calls this at the end of every run.
    func close()
}

/// The display a session measures and corrects: its transfer table, its DDC/CI controls and its mode.
@MainActor
public protocol CalibrationDisplay {
    /// The display's identity, mode and monitor settings as selected, saved in the record.
    var context: DisplayContext { get }

    /// Capture the exact starting state. Subsequent gains are cumulative relative to this baseline.
    func begin() throws
    /// Throws `CalibrationError.displayChanged` when the display has gone or is no longer in the
    /// mode it was selected in. The engine checks before and after every measurement.
    func validate() throws
    /// Write the baseline table scaled so that each channel's linear light changes by its gain,
    /// given the display's `gamma`. This replaces any gains set before; it does not compound them.
    func setCumulativeGains(_ gains: RGBGains, gamma: Double) throws
    /// Write the baseline table back. The engine calls this at the end of every run whose `begin`
    /// succeeded.
    func restore() throws
    /// Read one VCP control over DDC/CI. Throws `CalibrationError.controlUnavailable` when the
    /// monitor doesn't answer.
    func readControl(_ code: UInt8) throws -> DDCValue
    /// Write one VCP control over DDC/CI. The monitor keeps the value and `restore()` doesn't undo
    /// it: the caller writes the original back.
    func writeControl(_ code: UInt8, value: UInt16) throws
}

public struct CalibrationConfiguration: Codable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case mode = "mode"
        case settlingSeconds = "settlingSeconds"
        case samplingSeconds = "samplingSeconds"
        case minimumSamples = "minimumSamples"
        case maximumPasses = "maximumPasses"
        case targetDeltaE = "targetDeltaE"
        case gate = "gate"
        case metric = "metric"
        case observer = "observer"
        case viewerObserver = "viewerObserver"
        case primarySpectra = "primarySpectra"
    }

    public var mode: CalibrationMode
    public var settlingSeconds: Double = 0.5
    public var samplingSeconds: Double = 2
    public var minimumSamples: Int = 3
    public var maximumPasses: Int = 3
    public var targetDeltaE: Double = 2
    public var gate = QualityGate()
    /// How white error is scored for the gate, the target and the stopping rule.
    public var metric: WhiteErrorMetric = .ciede2000
    /// The observer the probe's XYZ uses. The iPhone ALS reports XYZ computed by iOS, taken as CIE 1931 2°.
    public var observer: Observer = .cie1931TwoDegree
    /// The observer that should see the result as D65, when it differs from the probe's. Requires
    /// `primarySpectra`: the display's primaries fix the exact transform between the two observers.
    public var viewerObserver: Observer?
    /// The display's primary spectra, needed for `viewerObserver`.
    public var primarySpectra: PrimarySpectra?

    public init(mode: CalibrationMode = .measureOnly) {
        self.mode = mode
    }

    /// Records written before metrics and observers existed decode as CIEDE2000 and CIE 1931 2°.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decode(CalibrationMode.self, forKey: .mode)
        settlingSeconds = try container.decode(Double.self, forKey: .settlingSeconds)
        samplingSeconds = try container.decode(Double.self, forKey: .samplingSeconds)
        minimumSamples = try container.decode(Int.self, forKey: .minimumSamples)
        maximumPasses = try container.decode(Int.self, forKey: .maximumPasses)
        targetDeltaE = try container.decode(Double.self, forKey: .targetDeltaE)
        gate = try container.decode(QualityGate.self, forKey: .gate)
        metric = try container.decodeIfPresent(WhiteErrorMetric.self, forKey: .metric) ?? .ciede2000
        observer = try container.decodeIfPresent(Observer.self, forKey: .observer) ?? .cie1931TwoDegree
        viewerObserver = try container.decodeIfPresent(Observer.self, forKey: .viewerObserver)
        primarySpectra = try container.decodeIfPresent(PrimarySpectra.self, forKey: .primarySpectra)
    }

    /// The white to steer to, in the probe's observer: D65 itself, or the white the viewer sees as D65.
    public func whiteTarget() throws -> Chromaticity {
        guard let standard = observer.d65 else {
            throw CalibrationError.invalidConfiguration
        }
        guard let viewer = viewerObserver, viewer != observer else {
            return standard
        }
        guard
            let spectra = primarySpectra,
            let target = try? ObserverTransform.target(measuredIn: observer, d65For: viewer, spectra: spectra)
        else {
            throw CalibrationError.invalidConfiguration
        }
        return target
    }
}

public extension CalibrationProbe {
    /// Existing iPhone ALS sources retain their historical CIE 1931 2° assumption.
    var observer: Observer {
        .cie1931TwoDegree
    }
}
