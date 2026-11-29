import D65Core
import D65Measurement

extension CalibrationEngine {
    /// What every correction pass of a run is measured and scored against.
    private struct CorrectionInputs {
        /// The baseline white, net of `ambient`.
        let white: XYZ
        let ambient: XYZ
        let target: Chromaticity
        let metric: WhiteErrorMetric
    }

    /// The strongest fraction of the full correction, in twentieths, that the quality gate predicts
    /// to be an improvement on `before`; nil when none is.
    private static func firstCorrection(
        white: XYZ,
        target: Chromaticity,
        before: Double,
        configuration config: CalibrationConfiguration,
    ) -> RGBGains? {
        let metric = config.metric
        let full = WhitePointSolver.gains(measuredWhite: white, target: target)
        for step in stride(from: 20, through: 1, by: -1) {
            let candidate = CorrectionRequest(gains: full, alpha: Double(step) / 20).resolved()
            let predicted = WhitePointSolver.predictedWhite(after: candidate, measuredWhite: white)
            if config.gate.verdict(
                preDeltaE: before,
                postDeltaE: metric.whiteError(predicted, target: target),
                luminanceScale: predicted.y / white.y,
            ) == .improved {
                return candidate
            }
        }
        return nil
    }

    /// Judge a measured pass against the gate and the stopping rules, keeping it as the best when it
    /// beats the best so far. True when the session ends with it; the record then has its outcome.
    private static func concludes(
        _ pass: CorrectionPass,
        white: XYZ,
        previous: Double,
        record: inout ExperimentRecord,
    ) -> Bool {
        let config = record.configuration
        guard pass.measured.y / white.y >= 1 - config.gate.maximumLuminanceLoss else {
            record.outcome = .rejected
            record.terminationReason = "Measured luminance loss exceeded the quality gate"
            return true
        }
        if pass.deltaE < (record.bestDeltaE ?? .infinity) {
            record.bestDeltaE = pass.deltaE
            record.bestGains = pass.gains
        }
        if pass.deltaE <= config.targetDeltaE {
            record.outcome = .converged
            record.terminationReason = "Measured white reached target tolerance"
            return true
        }
        if pass.deltaE >= previous - 0.3 {
            record.outcome = .stoppedImproving
            record.terminationReason = "Measured improvement was below 0.3 ΔE00"
            return true
        }
        return false
    }

    /// Correct the baseline `white` in passes (`.calibrate`) and give the record its outcome.
    func correct(
        white: XYZ,
        ambient: XYZ,
        record: inout ExperimentRecord,
        boundaries: Boundaries,
    ) async throws {
        let config = record.configuration
        let metric = config.metric, target = try config.whiteTarget()
        let before = metric.whiteError(white, target: target)
        if before <= config.gate.minimumPreCorrectionDeltaE {
            record.outcome = .confirmed
            record.bestGains = .identity
            record.bestDeltaE = before
            record.terminationReason = "Display already within tolerance"
            return
        }
        let selected = Self.firstCorrection(white: white, target: target, before: before, configuration: config)
        guard let first = selected else {
            record.outcome = .rejected
            record.terminationReason = "No predicted correction passed the quality gate"
            return
        }
        // Best state is local to this run. Baseline remains best if every correction regresses.
        record.bestDeltaE = before
        record.bestGains = .identity
        let inputs = CorrectionInputs(white: white, ambient: ambient, target: target, metric: metric)
        try await correctInPasses(from: first, before: before, inputs: inputs, record: &record, boundaries: boundaries)
    }

    /// Apply one fixed gain, 0.7 on blue, and measure the white it gives (`.gammaTest`).
    func testGamma(
        ambient: XYZ,
        target: Chromaticity,
        record: inout ExperimentRecord,
        boundaries: Boundaries,
    ) async throws {
        let metric = record.configuration.metric
        transition(.applying, record: &record)
        let gains = RGBGains(r: 1, g: 1, b: 0.7)
        try apply(gains, record: &record, boundaries: boundaries)
        transition(.verifying, record: &record)
        let measured = try await measure(.white, record: &record, boundaries: boundaries).subtracting(ambient)
        record.passes.append(CorrectionPass(
            number: 1,
            gains: gains,
            measured: measured,
            deltaE: metric.whiteError(measured, target: target),
        ))
        record.outcome = .measured
        record.terminationReason = "Fixed gamma gain tested"
    }

    /// Pass after pass from `first`, multiplying each residual correction into the cumulative gains,
    /// until a pass or the predicted luminance of its residual ends the session, or `maximumPasses`
    /// passes have run.
    private func correctInPasses(
        from first: RGBGains,
        before: Double,
        inputs: CorrectionInputs,
        record: inout ExperimentRecord,
        boundaries: Boundaries,
    ) async throws {
        let config = record.configuration
        var cumulative = first
        var previous = before
        for number in 1 ... config.maximumPasses {
            let pass = try await measurePass(
                number,
                gains: cumulative,
                inputs: inputs,
                record: &record,
                boundaries: boundaries,
            )
            if Self.concludes(pass, white: inputs.white, previous: previous, record: &record) {
                return
            }
            if number == config.maximumPasses {
                break
            }
            let residual = WhitePointSolver.gains(measuredWhite: pass.measured, target: inputs.target)
            cumulative = RGBGains(
                r: cumulative.r * residual.r,
                g: cumulative.g * residual.g,
                b: cumulative.b * residual.b,
            )
            let predicted = WhitePointSolver.predictedWhite(after: residual, measuredWhite: pass.measured)
            guard predicted.y / inputs.white.y >= 1 - config.gate.maximumLuminanceLoss else {
                record.outcome = .rejected
                record.terminationReason = "Residual correction would exceed cumulative luminance loss"
                return
            }
            previous = pass.deltaE
        }
        record.outcome = .exhausted
        record.terminationReason = "Maximum correction passes reached above target tolerance"
    }

    /// Pass `number`: apply `gains`, measure the white they give and add the pass to the record.
    private func measurePass(
        _ number: Int,
        gains: RGBGains,
        inputs: CorrectionInputs,
        record: inout ExperimentRecord,
        boundaries: Boundaries,
    ) async throws -> CorrectionPass {
        transition(.applying, record: &record)
        onProgress?(.applying(pass: number, gains: gains))
        try apply(gains, record: &record, boundaries: boundaries)
        transition(.verifying, record: &record)
        onProgress?(.verifying(pass: number))
        let measured = try await measure(.white, record: &record, boundaries: boundaries).subtracting(inputs.ambient)
        guard measured.y > 0 else {
            throw CalibrationError.invalidMeasurement
        }
        let error = inputs.metric.whiteError(measured, target: inputs.target)
        let pass = CorrectionPass(number: number, gains: gains, measured: measured, deltaE: error)
        record.passes.append(pass)
        onProgress?(.passMeasured(pass))
        return pass
    }

    private func apply(_ gains: RGBGains, record: inout ExperimentRecord, boundaries: Boundaries) throws {
        var application = GainApplication(gains: gains, gamma: record.gamma, attemptedAt: boundaries.clock.now)
        defer { record.applications.append(application) }
        do { try boundaries.display.setCumulativeGains(gains, gamma: record.gamma) } catch {
            application.failure = String(describing: error)
            throw error
        }
    }
}
