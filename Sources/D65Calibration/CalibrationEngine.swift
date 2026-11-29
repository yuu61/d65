import D65Core
import D65Display
import D65Measurement

// swiftlint:disable:next unused_import - macOS finds log and hypot without it; Windows does not
import Foundation

/// One serialized workflow shared by CLI and app. Hardware/network/UI are injected boundaries.
@MainActor
public final class CalibrationEngine {
    /// Where the current or latest run is in its lifecycle: `.idle` before the first run, `.finished`
    /// after one has ended. The record's `stateHistory` keeps every step.
    public private(set) var state: CalibrationState = .idle
    /// Progress for presentation only; the record remains the source of truth.
    public var onProgress: ((CalibrationProgress) -> Void)?

    private var running = false

    /// An idle engine. It holds no hardware: each run is given its display, probe and presenter.
    public init() {
        // Nothing to set up: every dependency arrives with `run`.
    }

    /// CIEDE2000 white error at Y=1, the default metric. Sessions use their configured metric.
    public static func whiteError(_ white: XYZ) -> Double {
        WhiteErrorMetric.ciede2000.whiteError(white)
    }

    static func classify(_ error: Error) -> CalibrationFailure {
        switch error {
        case let error as CalibrationError:
            failure(for: error)

        case let error as MeasurementError:
            failure(for: error)

        case is TransferTransactionError, is DisplayOutputError:
            .outputFailed

        default:
            .other
        }
    }

    /// The baseline and best measured white under every metric, so a session can be compared in each.
    static func metricReports(baseline: XYZ?, record: ExperimentRecord) -> [MetricReport]? {
        guard let baseline, let target = try? record.configuration.whiteTarget() else {
            return nil
        }
        let chosen = record.configuration.metric
        let bestPass = record.bestGains.flatMap { gains in record.passes.last { $0.gains == gains } }
        let best = bestPass?.measured ?? baseline
        return WhiteErrorMetric.allCases.map { metric in
            MetricReport(
                metric: metric,
                baseline: metric.whiteError(baseline, target: target),
                best: metric == chosen ? (record.bestDeltaE ?? metric.whiteError(best, target: target))
                    : metric.whiteError(best, target: target),
            )
        }
    }

    static func xyDistance(_ first: XYZ, _ second: XYZ) -> Double {
        guard let a = first.chromaticity, let b = second.chromaticity else {
            return .infinity
        }
        return hypot(a.x - b.x, a.y - b.y)
    }

    static func matches(_ value: XYZ, _ baseline: XYZ) -> Bool {
        abs(value.y / baseline.y - 1) <= 0.05 && xyDistance(value, baseline) <= 0.002
    }

    private static func failure(for error: CalibrationError) -> CalibrationFailure {
        switch error {
        case .disconnected:
            .disconnected

        case .displayChanged:
            .displayChanged

        case .invalidMeasurement:
            .invalidMeasurement

        case .invalidConfiguration, .busy:
            .invalidConfiguration

        case .controlUnavailable, .writeFailed:
            .controlFailed

        case .restorationUnverified:
            .restorationFailed
        }
    }

    private static func failure(for error: MeasurementError) -> CalibrationFailure {
        switch error {
        case .insufficientSamples:
            .insufficientSamples

        case .noConsensus:
            .noConsensus

        case .outOfRange:
            .invalidMeasurement
        }
    }

    /// The white `configuration` steers to, after checking its timings, pass count, target and gate
    /// and that it uses `probe`'s observer. Throws `CalibrationError.invalidConfiguration` otherwise.
    private static func validatedTarget(
        of configuration: CalibrationConfiguration,
        for probe: any CalibrationProbe,
    ) throws -> Chromaticity {
        guard
            configuration.settlingSeconds.isFinite, configuration.settlingSeconds >= 0,
            configuration.samplingSeconds.isFinite, configuration.samplingSeconds > 0,
            configuration.minimumSamples >= 2, configuration.maximumPasses > 0,
            configuration.targetDeltaE.isFinite, configuration.targetDeltaE > 0,
            configuration.gate.minimumPreCorrectionDeltaE.isFinite,
            configuration.gate.minimumPreCorrectionDeltaE >= 0,
            configuration.gate.maximumPostCorrectionDeltaE.isFinite,
            configuration.gate.maximumPostCorrectionDeltaE > 0,
            configuration.gate.maximumLuminanceLoss.isFinite,
            (0 ... 1).contains(configuration.gate.maximumLuminanceLoss)
        else {
            throw CalibrationError.invalidConfiguration
        }
        // The caller must supply XYZ for its declared observer. Never substitute another observer's D65.
        guard configuration.observer == probe.observer else {
            throw CalibrationError.invalidConfiguration
        }
        // D65, or the probe-observer white a different viewer sees as D65 on this display's primaries.
        return try configuration.whiteTarget()
    }

    /// Run one session in `configuration.mode` and return its record. However the run ends, the
    /// engine first restores what it captured from the display, closes the presenter and saves the
    /// record.
    ///
    /// Measurement and hardware failures and cancellation don't throw: they are the record's
    /// `outcome` and `failure`, and a restoration that failed is in `restorationErrors`. It throws
    /// `CalibrationError.busy` while another run is in progress, and `RecordSaveError`, which carries
    /// the record, when `recorder` can't store it.
    public func run(
        configuration: CalibrationConfiguration,
        display: any CalibrationDisplay,
        probe: any CalibrationProbe,
        presenter: any PatchPresenter,
        clock: any CalibrationClock,
        recorder: any ExperimentRecorder,
        softwareRevision: String,
    ) async throws -> ExperimentRecord {
        guard !running else {
            throw CalibrationError.busy
        }
        running = true
        state = .idle
        defer { running = false }
        var record = ExperimentRecord(
            startedAt: clock.now,
            softwareRevision: softwareRevision,
            configuration: configuration,
            display: display.context,
            probe: probe.identity,
        )
        let boundaries = Boundaries(display: display, probe: probe, presenter: presenter, clock: clock)
        var captured = false
        var baselineWhite: XYZ?
        do {
            let target = try Self.validatedTarget(of: configuration, for: probe)
            record.whiteTarget = target
            try Task.checkCancellation()
            try display.begin()
            captured = true
            transition(.measuring, record: &record)
            let baseline = try await measureBaseline(target: target, record: &record, boundaries: boundaries)
            baselineWhite = baseline.white
            try await runMode(baseline: baseline, target: target, record: &record, boundaries: boundaries)
        } catch is CancellationError {
            record.outcome = .cancelled
            record.terminationReason = "Session cancelled"
        } catch {
            record.outcome = .failed
            record.terminationReason = String(describing: error)
            record.failure = Self.classify(error)
        }
        record.metricReports = Self.metricReports(baseline: baselineWhite, record: record)
        finishRun(record: &record, captured: captured, boundaries: boundaries)
        // A storage failure is surfaced to the caller, never silently presented as a saved experiment.
        // The record travels with the error so the caller can still present what was measured.
        do { try recorder.save(record) } catch { throw RecordSaveError(
            record: record,
            underlying: String(describing: error),
        ) }
        return record
    }

    func transition(_ next: CalibrationState, record: inout ExperimentRecord) {
        state = next
        record.stateHistory.append(next)
    }

    /// Measure every patch of the sequence. The black patch is the ambient light, and every other
    /// patch is kept net of it; the grey ramp fits the gamma and the white is scored against `target`.
    private func measureBaseline(
        target: Chromaticity,
        record: inout ExperimentRecord,
        boundaries: Boundaries,
    ) async throws -> BaselineMeasurement {
        var emitted: [String: XYZ] = [:]
        var ambient = XYZ.zero
        for (index, patch) in CalibrationPatch.sequence.enumerated() {
            onProgress?(.patch(index: index, count: CalibrationPatch.sequence.count, patch: patch))
            let measurement = try await measure(patch, record: &record, boundaries: boundaries)
            if patch.name == "black" {
                ambient = measurement.mean
            } else {
                emitted[patch.name] = measurement.subtracting(ambient)
            }
        }
        guard let white = emitted["white"], white.y > 1 else {
            throw CalibrationError.invalidMeasurement
        }
        record.gamma = fitGamma(emitted)
        record.baselineDeltaE = record.configuration.metric.whiteError(white, target: target)
        return BaselineMeasurement(white: white, ambient: ambient)
    }

    private func fitGamma(_ emitted: [String: XYZ]) -> Double {
        guard let white = emitted["white"], white.y > 0 else {
            return 2.2
        }
        var sumXX = 0.0, sumXY = 0.0, count = 0
        for (name, level) in [("grey20", 0.2), ("grey40", 0.4), ("grey60", 0.6), ("grey80", 0.8)] {
            guard let y = emitted[name]?.y, y > 0.5, y < white.y else {
                continue
            }
            let x = log(level)
            sumXX += x * x
            sumXY += x * log(y / white.y)
            count += 1
        }
        return count >= 3 ? min(2.8, max(1.6, sumXY / sumXX)) : 2.2
    }

    /// What follows the baseline in `configuration.mode`; each mode gives the record its outcome.
    private func runMode(
        baseline: BaselineMeasurement,
        target: Chromaticity,
        record: inout ExperimentRecord,
        boundaries: Boundaries,
    ) async throws {
        switch record.configuration.mode {
        case .measureOnly:
            record.outcome = .measured
            record.terminationReason = "Measurement completed; no correction requested"

        case .calibrate:
            try await correct(white: baseline.white, ambient: baseline.ambient, record: &record, boundaries: boundaries)

        case .gammaTest:
            try await testGamma(ambient: baseline.ambient, target: target, record: &record, boundaries: boundaries)

        case .ddcTest, .brightnessTest, .effectTest:
            try await testControls(ambient: baseline.ambient, record: &record, boundaries: boundaries)
        }
    }

    /// The cleanup every run ends with: stop the probe, restore the display if `begin` captured it,
    /// close the presenter and stamp the end. A failed restoration fails the run.
    private func finishRun(record: inout ExperimentRecord, captured: Bool, boundaries: Boundaries) {
        onProgress?(.restoring)
        transition(.restoring, record: &record)
        boundaries.probe.stop()
        if captured {
            do { try boundaries.display.restore() } catch {
                record.restorationErrors.append(String(describing: error))
                record.outcome = .failed
                record.terminationReason = "Display restoration failed"
                record.failure = .restorationFailed
            }
        }
        boundaries.presenter.close()
        transition(.finished, record: &record)
        record.finishedAt = boundaries.clock.now
    }
}
