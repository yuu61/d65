import D65Display
import XCTest

final class DisplayInfoTests: XCTestCase {
    func testModeSignatureRoundsTheRefreshRate() {
        XCTAssertEqual(display(1, refreshRate: 59.94).modeSignature, "3840×2160@60")
        XCTAssertEqual(display(1, refreshRate: 143.86).modeSignature, "3840×2160@144")
    }

    func testPreferredIsTheFirstExternalDisplay() {
        let builtin = display(1, builtin: true)
        XCTAssertEqual(DisplayInfo.preferred(in: [builtin, display(3), display(2)])?.id, 3)
        XCTAssertEqual(DisplayInfo.preferred(in: [builtin])?.id, 1, "falls back to the built-in display")
        XCTAssertNil(DisplayInfo.preferred(in: []))
    }

    private func display(_ id: UInt32, builtin: Bool = false, refreshRate: Double = 60) -> DisplayInfo {
        DisplayInfo(
            id: id,
            identity: "uuid-\(id)",
            name: "Display \(id)",
            isBuiltin: builtin,
            width: 3_840,
            height: 2_160,
            refreshRate: refreshRate,
        )
    }
}
