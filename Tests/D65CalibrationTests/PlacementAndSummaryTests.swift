import D65Calibration
import D65Core
import D65Display
import D65Measurement
import XCTest

@MainActor
final class PlacementMonitorTests: XCTestCase {
    func testSettlesAfterSteadyReadings() async {
        var monitor = PlacementMonitor()
        let start = Date(timeIntervalSince1970: 0)
        var last = PlacementReading(state: .waiting)
        for i in 0 ... 7 {
            last = monitor.add(
                sample(128 + Double(i % 2)),
                stable: true,
                at: start.addingTimeInterval(Double(i) * 0.25),
            )
        }
        XCTAssertEqual(last.state, .settled)
        XCTAssertEqual(last.steadyFraction, 1)
    }

    func testMotionAndJumpsRestartTheRun() async {
        var monitor = PlacementMonitor()
        let t = Date(timeIntervalSince1970: 0)
        _ = monitor.add(sample(128), stable: true, at: t)
        XCTAssertEqual(monitor.add(sample(128), stable: false, at: t.addingTimeInterval(0.25)).state, .moving)
        _ = monitor.add(sample(128), stable: true, at: t.addingTimeInterval(0.5))
        let jumped = monitor.add(sample(90), stable: true, at: t.addingTimeInterval(1.9))
        XCTAssertEqual(jumped.state, .settling)
        XCTAssertEqual(jumped.steadyFraction, 0)
    }

    func testDarkAndSilentStates() async {
        var monitor = PlacementMonitor()
        let t = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(monitor.tick(at: t).state, .waiting)
        XCTAssertEqual(monitor.add(sample(1), stable: true, at: t).state, .tooDark)
        _ = monitor.add(sample(128), stable: true, at: t.addingTimeInterval(0.1))
        XCTAssertEqual(monitor.tick(at: t.addingTimeInterval(2)).state, .moving)
    }

    private func sample(_ y: Double) -> MeasurementSample {
        MeasurementSample(
            xyz: XYZ(x: y * 0.95, y: y, z: y * 1.09),
            lux: y,
        )
    }
}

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
