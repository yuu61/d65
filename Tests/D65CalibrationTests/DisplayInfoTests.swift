import D65Calibration
import D65Core
import D65Display
import XCTest

final class DisplayInfoTests: XCTestCase {
    private func display(_ id: UInt32, builtin: Bool = false, refreshRate: Double = 60) -> DisplayInfo {
        DisplayInfo(id: id, identity: "uuid-\(id)", name: "Display \(id)", isBuiltin: builtin,
                    width: 3840, height: 2160, refreshRate: refreshRate)
    }

    func testModeSignatureRoundsTheRefreshRate() {
        XCTAssertEqual(display(1, refreshRate: 59.94).modeSignature, "3840×2160@60")
        XCTAssertEqual(display(1, refreshRate: 143.86).modeSignature, "3840×2160@144")
    }

    /// The agent looks a correction up by the live display's signature, so both sides must agree.
    @MainActor func testStoredCorrectionUsesTheDisplaysSignature() {
        let record = ExperimentRecord(startedAt: Date(), softwareRevision: "t", configuration: .init(mode: .calibrate),
            display: DisplayContext(identity: "uuid-2", name: "K27", displayID: 2, width: 3840, height: 2160,
                                    refreshRate: 59.94),
            probe: ProbeIdentity(model: "p", build: "b"))
        let stored = StoredCorrection(record: record, gains: RGBGains(r: 1, g: 1, b: 0.9))
        XCTAssertEqual(stored.modeSignature, display(2, refreshRate: 60.0).modeSignature)
    }

    func testPreferredIsTheFirstExternalDisplay() {
        let builtin = display(1, builtin: true)
        XCTAssertEqual(DisplayInfo.preferred(in: [builtin, display(3), display(2)])?.id, 3)
        XCTAssertEqual(DisplayInfo.preferred(in: [builtin])?.id, 1, "falls back to the built-in display")
        XCTAssertNil(DisplayInfo.preferred(in: []))
    }
}
