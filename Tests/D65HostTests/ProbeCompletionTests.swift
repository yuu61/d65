import D65Calibration
import D65Core
@testable import D65Host
import D65Link
import XCTest

final class ProbeCompletionTests: XCTestCase {
    func testCancelledRunWithAnEarlierGoodPassStillAnnouncesCancellation() {
        guard case let .failure(code, _) = ProbeCompletionMessage.make(for: record(.cancelled)) else {
            XCTFail("cancel must not become an improved result")
            return
        }
        XCTAssertEqual(code, LinkFailure.cancelled.rawValue)
    }

    func testMeasurementOnlyUsesInformationalCompletion() {
        guard case let .failure(code, _) = ProbeCompletionMessage.make(for: record(.measured)) else {
            XCTFail("expected a typed informational completion")
            return
        }
        XCTAssertEqual(code, LinkFailure.measurementComplete.rawValue)
    }

    func testRestorationFailureOverridesAGoodMeasuredResult() {
        var record = record(.converged)
        record.restorationErrors = ["restore failed"]
        guard case let .failure(code, _) = ProbeCompletionMessage.make(for: record) else {
            XCTFail("restoration errors cannot announce success")
            return
        }
        XCTAssertEqual(code, LinkFailure.session.rawValue)
    }

    func testFailedRunWithEarlierGoodGainsStillAnnouncesFailure() {
        guard case let .failure(code, _) = ProbeCompletionMessage.make(for: record(.failed)) else {
            XCTFail("failed runs cannot announce success")
            return
        }
        XCTAssertEqual(code, LinkFailure.session.rawValue)
    }

    func testPredictionRejectionWithoutAnyAppliedPassIsANoChangeResult() {
        var record = record(.rejected)
        record.bestGains = nil
        record.bestDeltaE = nil
        guard case let .result(gains, before, after, verdict) = ProbeCompletionMessage.make(for: record) else {
            XCTFail("a rejected prediction is not a sensor failure")
            return
        }
        XCTAssertEqual(gains, .identity)
        XCTAssertEqual(before, after)
        XCTAssertEqual(verdict, .rejected)
    }

    private func record(_ outcome: CalibrationOutcome) -> ExperimentRecord {
        var record = ExperimentRecord(
            startedAt: Date(),
            softwareRevision: "test",
            configuration: .init(mode: .calibrate),
            display: .init(identity: "d", name: "test", displayID: 1, width: 1_920, height: 1_080, refreshRate: 60),
            probe: .init(model: "test", build: "test"),
        )
        record.outcome = outcome
        record.baselineDeltaE = 8
        record.bestDeltaE = 1
        record.bestGains = .init(r: 0.95, g: 1, b: 0.9)
        return record
    }
}
