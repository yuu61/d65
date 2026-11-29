import D65Agent
import D65Calibration
import D65Core
import D65Desktop
import D65Display
import Foundation
import XCTest

/// Every test is async: corelibs XCTest on Windows (Swift 6.1) can't call a synchronous test
/// method of a @MainActor test case.
@MainActor
final class DisplayStatusTextTests: XCTestCase {
    private let k27 = DisplayInfo(
        id: 2,
        identity: "uuid-1",
        name: "HAN K27",
        isBuiltin: false,
        width: 3_840,
        height: 2_160,
        refreshRate: 60,
    )

    func testHeldCorrection() async {
        XCTAssertEqual(status(correction()).statusLine, "Corrected · ΔE00 1.7 · 2 hours ago")
    }

    func testNotCalibrated() async {
        XCTAssertEqual(status(nil, .inactive).statusLine, "Not calibrated")
        XCTAssertEqual(status(nil, .inactive, builtin: true).statusLine, "Not calibrated · built-in")
    }

    func testStaleAndPausedAndPreviewing() async {
        XCTAssertEqual(
            status(correction(), verdict: .changed(.settingChanged(name: "contrast", calibrated: 50, current: 65)))
                .statusLine,
            "Stale · contrast 50 → 65",
        )
        XCTAssertEqual(status(correction(), .paused).statusLine, "Correction off · ΔE00 1.7 when on")
        XCTAssertEqual(status(correction(), .previewing).statusLine, "Previewing")
    }

    func testErrorWinsAndCautionNotes() async {
        XCTAssertEqual(
            status(correction(), error: "Couldn’t apply the correction").statusLine,
            "Couldn’t apply the correction",
        )
        XCTAssertEqual(
            status(correction(), verdict: .unverified("Monitor not answering over DDC")).note,
            "Can’t verify monitor settings: monitor not answering over ddc",
        )
        XCTAssertNil(status(correction()).note)
    }

    private func correction(_ createdAt: Date = Date(timeIntervalSinceNow: -7_200)) -> StoredCorrection {
        var record = ExperimentRecord(
            startedAt: Date(),
            softwareRevision: "t",
            configuration: .init(mode: .calibrate),
            display: DisplayContext(
                identity: k27.identity,
                name: k27.name,
                displayID: k27.id,
                width: 3_840,
                height: 2_160,
                refreshRate: 60,
                monitorSettings: ["contrast": 50],
            ),
            probe: ProbeIdentity(model: "p", build: "b"),
        )
        record.baselineDeltaE = 4.18
        record.bestDeltaE = 1.69
        return StoredCorrection(record: record, gains: RGBGains(r: 1, g: 1, b: 0.9), createdAt: createdAt)
    }

    private func status(
        _ correction: StoredCorrection?,
        _ hold: CorrectionHold.State = .held,
        verdict: GuardVerdict? = .unchanged,
        error: String? = nil,
        builtin: Bool = false,
    ) -> DisplayStatus {
        let display = builtin ? DisplayInfo(
            id: 1,
            identity: "b",
            name: "Built-in",
            isBuiltin: true,
            width: 3_024,
            height: 1_964,
            refreshRate: 120,
        ) : k27
        return DisplayStatus(display: display, correction: correction, hold: hold, verdict: verdict, error: error)
    }
}
