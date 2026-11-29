import D65Core
import D65Display
import D65Measurement

extension CalibrationEngine {
    /// One DDC/CI control under test: its code, its value before the test, the white measured
    /// before the test write, net of ambient, which restoring the value must reproduce, and that ambient.
    private struct ControlUnderTest {
        let code: UInt8
        let original: DDCValue
        let baseline: XYZ
        let ambient: XYZ
    }

    /// Write each control of the mode (`.ddcTest`, `.brightnessTest`, `.effectTest`), measure its
    /// effect, and write and verify its original value; the record gets the effects and its outcome.
    func testControls(ambient: XYZ, record: inout ExperimentRecord, boundaries: Boundaries) async throws {
        let candidates: [(UInt8, UInt16)]
        switch record.configuration.mode {
        case .brightnessTest:
            candidates = [(0x10, 100)]

        case .ddcTest:
            let red = try boundaries.display.readControl(0x16).current
            candidates = [(0x16, red > 25 ? red - 25 : 0)]

        default:
            candidates = [(0x12, 80), (0x6C, 100)]
        }
        for (code, value) in candidates {
            try await testControl(code, value: value, ambient: ambient, record: &record, boundaries: boundaries)
        }
        record.outcome = .measured
        record.terminationReason = "Control effects measured and restoration verified"
    }

    private func testControl(
        _ code: UInt8,
        value: UInt16,
        ambient: XYZ,
        record: inout ExperimentRecord,
        boundaries: Boundaries,
    ) async throws {
        let original = try boundaries.display.readControl(code)
        let baseline = try await measure(.white, record: &record, boundaries: boundaries).subtracting(ambient)
        guard baseline.y > 0 else {
            throw CalibrationError.invalidMeasurement
        }
        let control = ControlUnderTest(code: code, original: original, baseline: baseline, ambient: ambient)
        // Treat even a failed write as potentially effective: always attempt restoration.
        var restoredByValue = false
        do {
            let after = try await measureEffect(of: value, on: control, record: &record, boundaries: boundaries)
            transition(.restoring, record: &record)
            try writeControl(code, value: original.current, purpose: "restore", record: &record, boundaries: boundaries)
            restoredByValue = true
            let restored = try await verifyRestoration(of: control, record: &record, boundaries: boundaries)
            record.controls.append(ControlExperiment(
                code: code,
                original: original.current,
                requested: value,
                baseline: baseline,
                after: after,
                restored: restored,
                effective: abs(after.y / baseline.y - 1) > 0.05 || Self.xyDistance(
                    after,
                    baseline,
                ) > 0.002,
            ))
        } catch {
            if !restoredByValue {
                do {
                    try writeControl(
                        code,
                        value: original.current,
                        purpose: "restore",
                        record: &record,
                        boundaries: boundaries,
                    )
                } catch { record.restorationErrors.append("VCP \(code): \(error)") }
            }
            record.restorationErrors.append("VCP \(code): sensor restoration could not be verified")
            throw error
        }
    }

    /// Write the test `value` and measure the white it gives, net of ambient.
    private func measureEffect(
        of value: UInt16,
        on control: ControlUnderTest,
        record: inout ExperimentRecord,
        boundaries: Boundaries,
    ) async throws -> XYZ {
        transition(.applying, record: &record)
        try writeControl(control.code, value: value, purpose: "test", record: &record, boundaries: boundaries)
        transition(.verifying, record: &record)
        return try await measure(.white, record: &record, boundaries: boundaries).subtracting(control.ambient)
    }

    /// Measure the white after the original value was written back and check that it reproduces the
    /// baseline, searching brightness by measurement when it doesn't. Returns the restored white.
    private func verifyRestoration(
        of control: ControlUnderTest,
        record: inout ExperimentRecord,
        boundaries: Boundaries,
    ) async throws -> XYZ {
        var restored = try await measure(.white, record: &record, boundaries: boundaries).subtracting(control.ambient)
        if control.code == 0x10, !Self.matches(restored, control.baseline) {
            // Brightness readback may not describe the baseline. Search the measured response.
            restored = try await searchBrightness(of: control, from: restored, record: &record, boundaries: boundaries)
        }
        guard Self.matches(restored, control.baseline) else {
            throw CalibrationError.restorationUnverified(control.code)
        }
        return restored
    }

    /// Binary-search the control's value, at most eight writes, for a white that matches the
    /// baseline. Returns the last white measured, `start` when nothing was written.
    private func searchBrightness(
        of control: ControlUnderTest,
        from start: XYZ,
        record: inout ExperimentRecord,
        boundaries: Boundaries,
    ) async throws -> XYZ {
        var restored = start
        var low = 0, high = Int(min(control.original.maximum, 100))
        for _ in 0 ..< 8 where low <= high {
            let midpoint = (low + high) / 2
            try writeControl(
                control.code,
                value: UInt16(midpoint),
                purpose: "measured restore",
                record: &record,
                boundaries: boundaries,
            )
            restored = try await measure(.white, record: &record, boundaries: boundaries).subtracting(control.ambient)
            if Self.matches(restored, control.baseline) {
                break
            }
            if restored.y < control.baseline.y {
                low = midpoint + 1
            } else {
                high = midpoint - 1
            }
        }
        return restored
    }

    private func writeControl(
        _ code: UInt8,
        value: UInt16,
        purpose: String,
        record: inout ExperimentRecord,
        boundaries: Boundaries,
    ) throws {
        var attempt = ControlWriteAttempt(code: code, value: value, purpose: purpose, attemptedAt: boundaries.clock.now)
        defer { record.controlWrites.append(attempt) }
        do { try boundaries.display.writeControl(code, value: value) } catch {
            attempt.failure = String(describing: error)
            throw error
        }
    }
}
