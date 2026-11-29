import D65Calibration
import D65Core
import XCTest

@MainActor
final class MetricAndObserverTests: XCTestCase {
    func testCAM16UCSSessionsScoreAndReportInBothMetrics() async throws {
        var configuration = CalibrationConfiguration(mode: .calibrate)
        configuration.metric = .cam16ucs
        let record = try await run(configuration) { _ in Chromaticity.d65.xyz(luminance: 95) }
        XCTAssertEqual(record.outcome, .converged)
        XCTAssertEqual(record.whiteErrorMetric, WhiteErrorMetric.cam16ucs.definition)
        XCTAssertEqual(record.observer, .cie1931TwoDegree)
        let baseline = try XCTUnwrap(record.baselineDeltaE)
        XCTAssertEqual(baseline, WhiteErrorMetric.cam16ucs.whiteError(MetricFakeProbePublic.white), accuracy: 1e-9)
        let reports = try XCTUnwrap(record.metricReports)
        XCTAssertEqual(reports.map(\.metric), [.ciede2000, .cam16ucs])
        XCTAssertEqual(reports[1].baseline, baseline, accuracy: 1e-9)
        XCTAssertEqual(reports[0].baseline, CalibrationEngine.whiteError(MetricFakeProbePublic.white), accuracy: 1e-9)
        XCTAssertEqual(reports[0].best, 0, accuracy: 1e-6, "verified white is D65 itself")
        XCTAssertTrue(SessionSummary(record: record).detail.contains("ΔE CAM16-UCS"))
    }

    func testCIE2015ObserverTargetsAreEnabledAndUsedForSolvingAndReporting() async throws {
        for observer in [Observer.cie2015TwoDegree, .cie2015TenDegree] {
            let target = try XCTUnwrap(observer.d65)
            for metric in WhiteErrorMetric.allCases {
                var configuration = CalibrationConfiguration(mode: .calibrate)
                configuration.observer = observer
                configuration.metric = metric
                let display = MetricFakeDisplayPublic()
                let record = try await CalibrationEngine().run(
                    configuration: configuration,
                    boundaries: .init(
                        display: display,
                        probe: MetricFakeProbePublic(observer: observer) { _ in
                            target.xyz(luminance: 95)
                        },
                        presenter: MetricFakePresenterPublic(),
                        clock: MetricClockPublic(),
                    ),
                    recorder: MetricRecorderPublic(),
                    softwareRevision: "t",
                )
                XCTAssertEqual(record.outcome, .converged)
                XCTAssertEqual(display.begins, 1)
                XCTAssertEqual(record.observer, observer)
                XCTAssertEqual(
                    try XCTUnwrap(record.baselineDeltaE),
                    metric.whiteError(metricWhite, target: target),
                    accuracy: 1e-10,
                )
                XCTAssertEqual(
                    try XCTUnwrap(display.applied.first),
                    WhitePointSolver.gains(measuredWhite: metricWhite, target: target),
                )
                XCTAssertEqual(try XCTUnwrap(record.bestDeltaE), 0, accuracy: 1e-9)
                for report in try XCTUnwrap(record.metricReports) {
                    XCTAssertEqual(report.best, 0, accuracy: 1e-9)
                }
            }
        }
    }

    func testResidualSolveKeepsTheSelectedObserverTarget() async throws {
        let observer = Observer.cie2015TenDegree
        let target = try XCTUnwrap(observer.d65)
        let initial = try XCTUnwrap(metricWhite.chromaticity)
        let halfway = Chromaticity(x: (initial.x + target.x) / 2, y: (initial.y + target.y) / 2).xyz(luminance: 95)
        var configuration = CalibrationConfiguration(mode: .calibrate)
        configuration.observer = observer
        configuration.targetDeltaE = 0.1
        let display = MetricFakeDisplayPublic()
        let record = try await CalibrationEngine().run(
            configuration: configuration,
            boundaries: .init(
                display: display,
                probe: MetricFakeProbePublic(observer: observer) { index in
                    index == 0 ? halfway : target.xyz(luminance: 93)
                },
                presenter: MetricFakePresenterPublic(),
                clock: MetricClockPublic(),
            ),
            recorder: MetricRecorderPublic(),
            softwareRevision: "t",
        )
        XCTAssertEqual(record.outcome, .converged)
        XCTAssertEqual(record.passes.count, 2)
        let first = try XCTUnwrap(display.applied.first)
        let second = try XCTUnwrap(display.applied.dropFirst().first)
        let expectedResidual = WhitePointSolver.gains(measuredWhite: halfway, target: target)
        XCTAssertEqual(second.r, first.r * expectedResidual.r, accuracy: 1e-12)
        XCTAssertEqual(second.g, first.g * expectedResidual.g, accuracy: 1e-12)
        XCTAssertEqual(second.b, first.b * expectedResidual.b, accuracy: 1e-12)
    }

    func testChangingTheObserverCannotRelabelAnExisting1931Probe() async throws {
        var configuration = CalibrationConfiguration(mode: .calibrate)
        configuration.observer = .cie2015TenDegree
        let display = MetricFakeDisplayPublic()
        let record = try await CalibrationEngine().run(
            configuration: configuration,
            boundaries: .init(
                display: display,
                probe: MetricFakeProbePublic(observer: .cie1931TwoDegree) { _ in .zero },
                presenter: MetricFakePresenterPublic(),
                clock: MetricClockPublic(),
            ),
            recorder: MetricRecorderPublic(),
            softwareRevision: "t",
        )
        XCTAssertEqual(record.outcome, .failed)
        XCTAssertEqual(record.failure, .invalidConfiguration)
        XCTAssertEqual(display.begins, 0)
    }

    func testOlderRecordsDecodeWithDefaults() async throws {
        let configuration = try JSONDecoder().decode(CalibrationConfiguration.self, from: Data("""
        {"mode":"calibrate","settlingSeconds":0.5,"samplingSeconds":2,"minimumSamples":3,"maximumPasses":3,
         "targetDeltaE":2,\
        "gate":{"minimumPreCorrectionDeltaE":2.5,"maximumPostCorrectionDeltaE":5,"maximumLuminanceLoss":0.2}}
        """.utf8))
        XCTAssertEqual(configuration.metric, .ciede2000)
        XCTAssertEqual(configuration.observer, .cie1931TwoDegree)
    }

    private func run(
        _ configuration: CalibrationConfiguration,
        verification: @escaping (Int) -> XYZ,
    ) async throws -> ExperimentRecord {
        let display = MetricFakeDisplayPublic()
        let probe = MetricFakeProbePublic(observer: .cie1931TwoDegree, verification: verification)
        return try await CalibrationEngine().run(
            configuration: configuration,
            boundaries: .init(
                display: display,
                probe: probe,
                presenter: MetricFakePresenterPublic(),
                clock: MetricClockPublic(),
            ),
            recorder: MetricRecorderPublic(),
            softwareRevision: "t",
        )
    }
}
