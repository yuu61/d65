import D65Calibration
import D65Core
import D65Link
import XCTest

@MainActor
final class CalibrationEngineTests: XCTestCase {
    func testConvergenceRestoresExactBaselineAndRecordsResolvedGains() async throws {
        let fixture = Fixture()
        fixture.probe.verification = { _ in Chromaticity.d65.xyz(luminance: 95) }
        let record = try await fixture.run(.calibrate)
        XCTAssertEqual(record.outcome, .converged)
        XCTAssertEqual(record.passes.count, 1)
        XCTAssertEqual(record.gamma, 2.2, accuracy: 1e-10)
        XCTAssertEqual(record.passes[0].gains, fixture.display.applied[0])
        XCTAssertEqual(fixture.display.table, [0.1, 0.4, 0.8])
        XCTAssertEqual(fixture.display.restores, 1)
        XCTAssertTrue(fixture.presenter.closed)
        XCTAssertEqual(record.stateHistory.suffix(2), [.restoring, .finished])
        XCTAssertEqual(fixture.recorder.records.count, 1)
    }

    func testAlreadyAcceptableWhiteDoesNotApplyCorrection() async throws {
        let fixture = Fixture()
        fixture.probe.initialWhite = Chromaticity.d65.xyz(luminance: 100)
        let record = try await fixture.run(.calibrate)
        XCTAssertEqual(record.outcome, .confirmed)
        XCTAssertTrue(fixture.display.applied.isEmpty)
        XCTAssertEqual(record.bestGains, .identity)
    }

    func testRegressionKeepsBaselineAndDoesNotClaimConvergence() async throws {
        let fixture = Fixture()
        fixture.probe.verification = { _ in Chromaticity(x: 0.28, y: 0.30).xyz(luminance: 95) }
        let record = try await fixture.run(.calibrate)
        XCTAssertEqual(record.outcome, .stoppedImproving)
        XCTAssertEqual(record.bestGains, .identity)
        XCTAssertEqual(record.bestDeltaE, record.baselineDeltaE)
        XCTAssertEqual(fixture.display.restores, 1)
    }

    func testMeasuredLuminanceLossRejectsEvenAWhiteOnTarget() async throws {
        let fixture = Fixture()
        fixture.probe.verification = { _ in Chromaticity.d65.xyz(luminance: 60) }
        let record = try await fixture.run(.calibrate)
        XCTAssertEqual(record.outcome, .rejected)
        XCTAssertEqual(record.bestGains, .identity)
        XCTAssertEqual(fixture.display.restores, 1)
    }

    func testMissingGammaVerificationStillRestores() async throws {
        let fixture = Fixture()
        fixture.probe.missingAt = 13
        let record = try await fixture.run(.gammaTest)
        XCTAssertEqual(record.outcome, .failed)
        XCTAssertEqual(fixture.display.applied.count, 1)
        XCTAssertEqual(record.applications.count, 1)
        XCTAssertNotNil(record.attempts.last?.failure)
        XCTAssertEqual(fixture.display.restores, 1)
        XCTAssertEqual(fixture.display.table, [0.1, 0.4, 0.8])
    }

    func testDisconnectAfterDDCWriteAttemptsRestoration() async throws {
        let fixture = Fixture()
        fixture.probe.disconnectAt = 14 // 12 initial patches, baseline, then post-write reading
        let record = try await fixture.run(.brightnessTest)
        XCTAssertEqual(record.outcome, .failed)
        XCTAssertEqual(fixture.display.writes.map(\.1), [100, 30])
        XCTAssertFalse(record.restorationErrors.isEmpty)
        XCTAssertEqual(fixture.display.restores, 1)
    }

    func testFailedWriteStillRestoresPotentiallyChangedControl() async throws {
        let fixture = Fixture()
        fixture.display.failNextWrite = true
        let record = try await fixture.run(.brightnessTest)
        XCTAssertEqual(record.outcome, .failed)
        XCTAssertEqual(fixture.display.writes.map(\.1), [100, 30])
        XCTAssertEqual(fixture.display.controls[0x10], 30)
        XCTAssertEqual(record.controlWrites.count, 2)
        XCTAssertNotNil(record.controlWrites.first?.failure)
        XCTAssertEqual(record.controlWrites.last?.purpose, "restore")
    }

    func testGammaApplyFailureRestores() async throws {
        let fixture = Fixture()
        fixture.display.failApply = true
        let record = try await fixture.run(.calibrate)
        XCTAssertEqual(record.outcome, .failed)
        XCTAssertEqual(fixture.display.restores, 1)
    }

    func testBestPassDoesNotLeakAcrossConsecutiveSessions() async throws {
        let fixture = Fixture()
        fixture.probe.verification = { _ in Chromaticity.d65.xyz(luminance: 95) }
        let first = try await fixture.run(.calibrate)
        fixture.probe.count = 0
        fixture.probe.verification = { _ in Chromaticity(x: 0.307, y: 0.325).xyz(luminance: 95) }
        var config = CalibrationConfiguration(mode: .calibrate)
        config.maximumPasses = 1
        config.targetDeltaE = 0.01
        let second = try await fixture.run(config)
        XCTAssertEqual(first.outcome, .converged)
        XCTAssertEqual(second.outcome, .exhausted)
        XCTAssertGreaterThan(try XCTUnwrap(second.bestDeltaE), try XCTUnwrap(first.bestDeltaE))
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(fixture.display.restores, 2)
    }

    func testRestorationFailureIsReported() async throws {
        let fixture = Fixture()
        fixture.display.failRestore = true
        let record = try await fixture.run(.measureOnly)
        XCTAssertEqual(record.outcome, .failed)
        XCTAssertEqual(record.restorationErrors.count, 1)
        XCTAssertEqual(fixture.recorder.records.count, 1)
    }

    func testBrightnessRestorationUsesMeasuredResponse() async throws {
        let fixture = Fixture()
        fixture.display.controls[0x10] = 0 // readback does not represent baseline luminance
        fixture.probe.verification = { index in
            let luminances: [Double] = [100, 200, 60, 150, 96]
            return Fixture.white.scaled(by: luminances[min(index, luminances.count - 1)] / 100)
        }
        let record = try await fixture.run(.brightnessTest)
        XCTAssertEqual(record.outcome, .measured)
        XCTAssertEqual(fixture.display.writes.map(\.1), [100, 0, 50, 24])
        XCTAssertEqual(record.controls.count, 1)
        XCTAssertEqual(try XCTUnwrap(record.controls.first).restored.y, 96, accuracy: 0.001)
    }

    func testDisplayModeChangeAbortsBeforeApplying() async throws {
        let fixture = Fixture()
        fixture.display.failValidationAt = 3
        let record = try await fixture.run(.calibrate)
        XCTAssertEqual(record.outcome, .failed)
        XCTAssertTrue(fixture.display.applied.isEmpty)
        XCTAssertEqual(fixture.display.restores, 1)
    }

    func testInvalidDiagnosticSamplesCanStillBeRecorded() async throws {
        let fixture = Fixture()
        fixture.probe.verification = { _ in XYZ(x: .nan, y: 100, z: 109) }
        let record = try await fixture.run(.gammaTest)
        XCTAssertEqual(record.outcome, .failed)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try JSONExperimentRecorder(directory: directory).save(record)
        let data = try Data(contentsOf: directory.appendingPathComponent(record.id.uuidString + ".json"))
        let decoded = try ExperimentRecord.decode(data)
        XCTAssertTrue(try XCTUnwrap(decoded.attempts.last?.samples.first).sample.xyz.x.isNaN)
        XCTAssertNotNil(decoded.attempts.last?.failure)
        XCTAssertEqual(decoded.applications.count, 1)
    }

    func testProgressReportsEveryPatchAndPass() async throws {
        let fixture = Fixture()
        fixture.probe.verification = { _ in Chromaticity.d65.xyz(luminance: 95) }
        var patches: [String] = [], passes: [Int] = [], restoring = false
        fixture.engine.onProgress = { progress in
            switch progress {
            case let .patch(_, _, patch):
                patches.append(patch.name)

            case let .passMeasured(pass):
                passes.append(pass.number)

            case .restoring:
                restoring = true

            default:
                break
            }
        }
        _ = try await fixture.run(.calibrate)
        XCTAssertEqual(patches, CalibrationPatch.sequence.map(\.name))
        XCTAssertEqual(passes, [1])
        XCTAssertTrue(restoring)
    }

    func testFailureKindAndPhaseAreRecorded() async throws {
        let fixture = Fixture()
        fixture.probe.missingAt = 5 // blue
        let record = try await fixture.run(.calibrate)
        XCTAssertEqual(record.failure, .insufficientSamples)
        XCTAssertEqual(record.failedPhase, "blue")
    }

    func testSaveFailureStillHandsBackTheRestoredRecord() async throws {
        let fixture = Fixture()
        fixture.recorder.fail = true
        do {
            _ = try await fixture.run(.measureOnly)
            XCTFail("save failure not reported")
        } catch let error as RecordSaveError {
            XCTAssertEqual(error.record.outcome, .measured)
            XCTAssertEqual(fixture.display.restores, 1)
        }
    }

    func testWhiteErrorDoesNotDependOnLuminanceScale() async {
        let white = Chromaticity(x: 0.30, y: 0.315).xyz()
        XCTAssertEqual(
            CalibrationEngine.whiteError(white.scaled(by: 10)),
            CalibrationEngine.whiteError(white.scaled(by: 1_000)),
            accuracy: 1e-10,
        )
    }

    func testRecordRoundTripRetainsConfigurationAndMeasurements() async throws {
        let fixture = Fixture()
        let record = try await fixture.run(.measureOnly)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try JSONExperimentRecorder(directory: directory).save(record)
        let data = try Data(contentsOf: directory.appendingPathComponent(record.id.uuidString + ".json"))
        let restored = try ExperimentRecord.decode(data)
        XCTAssertEqual(restored.id, record.id)
        XCTAssertEqual(restored.schemaVersion, 1)
        XCTAssertEqual(restored.softwareRevision, "test-revision")
        XCTAssertEqual(restored.display.identity, "display-1")
        XCTAssertEqual(restored.display.monitorSettings["contrast"], 50)
        XCTAssertEqual(restored.measurements.count, 12)
        XCTAssertEqual(restored.measurements[0].samples.count, 4)
        XCTAssertEqual(
            restored.attempts[0].samples[0].receivedAt.timeIntervalSince1970,
            record.attempts[0].samples[0].receivedAt.timeIntervalSince1970,
            accuracy: 0.000001,
        )
        XCTAssertEqual(restored.attempts.count, 12)
        XCTAssertEqual(restored.outcome, .measured)
    }
}
