import D65Calibration
import D65Core
import XCTest

@MainActor
final class ViewerObserverTests: XCTestCase {
    func testSessionSteersToTheWhiteTheViewerSeesAsD65() async throws {
        var configuration = CalibrationConfiguration(mode: .calibrate)
        configuration.viewerObserver = .cie2015TwoDegree
        configuration.primarySpectra = try spectra()
        let target = try configuration.whiteTarget()
        XCTAssertGreaterThan(hypot(target.x - 0.3127, target.y - 0.3290), 0.002)
        // The probe reports exactly that corrected white after the first pass.
        let record = try await CalibrationEngine().run(
            configuration: configuration,
            boundaries: .init(
                display: MetricFakeDisplayPublic(),
                probe: MetricFakeProbePublic(observer: .cie1931TwoDegree) { _ in target.xyz(luminance: 95) },
                presenter: MetricFakePresenterPublic(),
                clock: MetricClockPublic(),
            ),
            recorder: MetricRecorderPublic(),
            softwareRevision: "t",
        )
        XCTAssertEqual(record.outcome, .converged)
        XCTAssertEqual(record.whiteTarget, target)
        XCTAssertEqual(record.viewerObserver, .cie2015TwoDegree)
        XCTAssertEqual(record.primarySpectraSource, "lasers.csv")
        XCTAssertEqual(try XCTUnwrap(record.bestDeltaE), 0, accuracy: 1e-9, "zero error against the corrected target")
        XCTAssertGreaterThan(CalibrationEngine.whiteError(target.xyz()), 0.5, "but not zero against standard D65")
    }

    func testViewerWithoutSpectraIsRefusedBeforeTouchingTheDisplay() async throws {
        var configuration = CalibrationConfiguration(mode: .calibrate)
        configuration.viewerObserver = .cie2015TenDegree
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
        XCTAssertEqual(display.begins, 0)
    }

    func testSameViewerAsProbeNeedsNoSpectra() async throws {
        var configuration = CalibrationConfiguration(mode: .calibrate)
        configuration.viewerObserver = .cie1931TwoDegree
        XCTAssertEqual(try configuration.whiteTarget(), .d65)
    }

    func testSpectraStoreRoundTripsPerDisplay() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "/spectra.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try PrimarySpectraStore(url: url).save(spectra(), for: "uuid-1")
        let reloaded = PrimarySpectraStore(url: url)
        XCTAssertEqual(reloaded.spectra(for: "uuid-1"), try spectra())
        XCTAssertNil(reloaded.spectra(for: "uuid-2"))
        try reloaded.remove(for: "uuid-1")
        XCTAssertNil(PrimarySpectraStore(url: url).spectra(for: "uuid-1"))
    }

    private func spectra() throws -> PrimarySpectra {
        let grid = stride(from: 380.0, through: 780, by: 1).map(\.self)
        let g = { (peak: Double) in grid.map { exp(-0.5 * pow(($0 - peak) / 2, 2)) } } // laser-like: a large shift
        return try PrimarySpectra(wavelengths: grid, red: g(637), green: g(532), blue: g(465), source: "lasers.csv")
    }
}
