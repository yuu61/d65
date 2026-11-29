import D65Core
import D65Measurement

extension CalibrationEngine {
    /// The injected boundaries one run measures and writes through, as `run` was given them.
    struct Boundaries {
        let display: any CalibrationDisplay
        let probe: any CalibrationProbe
        let presenter: any PatchPresenter
        let clock: any CalibrationClock
    }

    /// The white measured at the start of a run, net of the ambient light, and that ambient light,
    /// which the black patch measured. Later white measurements are taken net of the same ambient.
    struct BaselineMeasurement {
        let white: XYZ
        let ambient: XYZ
    }

    /// Show `patch` and collect one sampling window from the probe. Once the window opens, the record
    /// gets the attempt, with its samples or its failure, and the measurement when there is one; a
    /// failure there other than cancellation also names the patch as the failed phase.
    func measure(
        _ patch: CalibrationPatch,
        record: inout ExperimentRecord,
        boundaries: Boundaries,
    ) async throws -> PatchMeasurement {
        try Task.checkCancellation()
        try boundaries.display.validate()
        try await boundaries.presenter.show(patch)
        let config = record.configuration
        let request = MeasurementRequest(
            sessionID: record.id,
            phase: patch.name,
            startedAt: boundaries.clock.now,
            settlingSeconds: config.settlingSeconds,
            samplingSeconds: config.samplingSeconds,
        )
        var attempt = MeasurementAttempt(request: request)
        do {
            try boundaries.probe.start(request)
            try await boundaries.clock.sleep(seconds: config.settlingSeconds + config.samplingSeconds)
            try Task.checkCancellation()
            try boundaries.display.validate()
            let samples = try boundaries.probe.finish(request)
            attempt.samples = samples
            let result = try MeasurementCollector(minimumCount: config.minimumSamples).collect(samples, for: request)
            record.attempts.append(attempt)
            record.measurements.append(result)
            return result
        } catch {
            attempt.failure = String(describing: error)
            if !(error is CancellationError) {
                record.failedPhase = patch.name
            }
            let pending = boundaries.probe.stop()
            if attempt.samples.isEmpty {
                attempt.samples = pending
            }
            record.attempts.append(attempt)
            throw error
        }
    }
}
