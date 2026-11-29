import D65Calibration
import D65Core
import XCTest

final class SessionSummaryTests: XCTestCase {
    func testOnlyImprovingOutcomesCanBeKept() {
        XCTAssertTrue(SessionSummary(record: record(.converged)).canKeep)
        XCTAssertTrue(SessionSummary(record: record(.exhausted, best: 2.6)).canKeep)
        XCTAssertFalse(SessionSummary(record: record(.stoppedImproving, best: 4.8, gains: .identity)).canKeep)
        XCTAssertFalse(SessionSummary(record: record(.confirmed, before: 1.2, best: 1.2, gains: .identity)).canKeep)
        XCTAssertFalse(SessionSummary(record: record(.rejected, gains: .identity)).canKeep)
        XCTAssertFalse(SessionSummary(record: record(.exhausted, before: 9, best: 6)).canKeep, "above the gate ceiling")
    }

    func testRestorationErrorsDominate() {
        var r = record(.converged)
        r.restorationErrors = ["displayChanged"]
        let summary = SessionSummary(record: r)
        XCTAssertEqual(summary.tone, .critical)
        XCTAssertFalse(summary.canKeep)
    }

    func testFailureNamesThePhase() {
        var r = record(.failed, before: nil, best: nil, gains: nil)
        r.failure = .noConsensus
        r.failedPhase = "blue"
        XCTAssertEqual(SessionSummary(record: r).title, "Readings for blue disagreed")
    }

    func testProbeVerdictReportsLevelledOffImprovementAsImproved() {
        XCTAssertEqual(SessionSummary.probeVerdict(for: record(.stoppedImproving, best: 2.6)), .improved)
        XCTAssertEqual(SessionSummary.probeVerdict(for: record(.rejected, gains: .identity)), .rejected)
    }

    private func record(
        _ outcome: CalibrationOutcome,
        before: Double? = 4.8,
        best: Double? = 0.6,
        gains: RGBGains? = RGBGains(r: 1, g: 1, b: 0.86),
    ) -> ExperimentRecord {
        var record = ExperimentRecord(
            startedAt: Date(),
            softwareRevision: "t",
            configuration: .init(mode: .calibrate),
            display: DisplayContext(
                identity: "d",
                name: "HAN K27",
                displayID: 2,
                width: 1,
                height: 1,
                refreshRate: 60,
            ),
            probe: ProbeIdentity(model: "p", build: "b"),
        )
        record.outcome = outcome
        record.baselineDeltaE = before
        record.bestDeltaE = best
        record.bestGains = gains
        return record
    }
}
