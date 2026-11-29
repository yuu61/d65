import D65Agent
import D65Calibration
import D65Core
import D65Display
import XCTest

@MainActor
final class CorrectionStoreTests: XCTestCase {
    func testRoundTripAndLookup() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "/c.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let r = record()
        try CorrectionStore(url: url).save(StoredCorrection(record: r, gains: XCTUnwrap(r.bestGains)))
        let reloaded = CorrectionStore(url: url)
        let found = try XCTUnwrap(reloaded.correction(for: "uuid-1", modeSignature: "3840×2160@60"))
        XCTAssertEqual(found.gains, r.bestGains)
        XCTAssertEqual(found.gamma, 2.11)
        XCTAssertNotNil(
            reloaded.correction(for: "uuid-1", modeSignature: "1920×1080@60"),
            "falls back to the display's latest",
        )
        try reloaded.remove(displayIdentity: "uuid-1")
        XCTAssertNil(CorrectionStore(url: url).correction(for: "uuid-1", modeSignature: "3840×2160@60"))
    }

    func testGuardDistinguishesUnchangedChangedAndUnverified() async throws {
        let r = record()
        let stored = try StoredCorrection(record: r, gains: XCTUnwrap(r.bestGains))
        let mode = "3840×2160@60"
        XCTAssertEqual(stored.guardedSettings, ["contrast": 50, "preset": 5])
        XCTAssertEqual(
            stored.check(modeSignature: mode, monitor: .values(["contrast": 50, "preset": 5, "displayMode": nil])),
            .unchanged,
            "a setting not recorded at calibration is not required now",
        )
        XCTAssertEqual(
            stored.check(modeSignature: mode, monitor: .values(["contrast": 65, "preset": nil])),
            .changed(.settingChanged(name: "contrast", calibrated: 50, current: 65)),
            "a change wins over an unreadable value",
        )
        XCTAssertEqual(
            stored.check(modeSignature: mode, monitor: .values(["contrast": 50, "preset": nil])),
            .unverified("Couldn’t read preset"),
        )
        XCTAssertEqual(
            stored.check(modeSignature: mode, monitor: .values([:])),
            .unverified("Couldn’t read contrast, preset"),
        )
        XCTAssertEqual(
            stored.check(modeSignature: mode, monitor: .unreachable),
            .unverified("Monitor not answering over DDC"),
        )
        XCTAssertEqual(
            stored.check(modeSignature: "2560×1440@60", monitor: .unreachable),
            .changed(.modeChanged(calibrated: mode, current: "2560×1440@60")),
            "mode needs no DDC",
        )
    }

    func testCorrectionWithoutMonitorSettingsIsUnguardedNotVerified() async {
        var r = record()
        r = ExperimentRecord(
            startedAt: Date(),
            softwareRevision: "t",
            configuration: .init(mode: .calibrate),
            display: DisplayContext(
                identity: "uuid-2",
                name: "HDMI panel",
                displayID: 3,
                width: 1_920,
                height: 1_080,
                refreshRate: 60,
                monitorSettings: ["brightness": 30],
            ),
            probe: ProbeIdentity(model: "p", build: "b"),
        )
        let stored = StoredCorrection(record: r, gains: RGBGains(r: 1, g: 1, b: 0.9))
        XCTAssertEqual(
            stored.check(modeSignature: "1920×1080@60", monitor: .unreachable),
            .unguarded,
            "brightness is recorded but never guarded",
        )
    }

    func testOlderStoresDecodeWithDefaults() async throws {
        let stored = try JSONDecoder().decode(StoredCorrection.self, from: Data("""
        {"id":"05C682F6-10F3-459E-A4E0-6D319CC6680D","displayIdentity":"d","displayName":"K27","width":3840,
         "height":2160,"refreshRate":60,"gains":{"r":0.98,"g":1,"b":0.93},"gamma":2.1,"baselineDeltaE":4.18,
         "deltaE":1.69,"createdAt":0,"monitorSettings":{"contrast":50}}
        """.utf8))
        XCTAssertNil(stored.metric)
    }

    /// The agent looks a correction up by the live display's signature, so both sides must agree.
    func testStoredCorrectionUsesTheDisplaysSignature() async {
        let record = ExperimentRecord(
            startedAt: Date(),
            softwareRevision: "t",
            configuration: .init(mode: .calibrate),
            display: DisplayContext(
                identity: "uuid-2",
                name: "K27",
                displayID: 2,
                width: 3_840,
                height: 2_160,
                refreshRate: 59.94,
            ),
            probe: ProbeIdentity(model: "p", build: "b"),
        )
        let stored = StoredCorrection(record: record, gains: RGBGains(r: 1, g: 1, b: 0.9))
        let display = DisplayInfo(
            id: 2,
            identity: "uuid-2",
            name: "K27",
            isBuiltin: false,
            width: 3_840,
            height: 2_160,
            refreshRate: 60,
        )
        XCTAssertEqual(stored.modeSignature, display.modeSignature)
    }

    private func record(contrast: UInt16 = 50) -> ExperimentRecord {
        var record = ExperimentRecord(
            startedAt: Date(),
            softwareRevision: "t",
            configuration: .init(mode: .calibrate),
            display: DisplayContext(
                identity: "uuid-1",
                name: "HAN K27",
                displayID: 2,
                width: 3_840,
                height: 2_160,
                refreshRate: 60,
                monitorSettings: ["contrast": contrast, "preset": 5],
            ),
            probe: ProbeIdentity(model: "iPhone18,4", build: "t"),
        )
        record.gamma = 2.11
        record.baselineDeltaE = 4.8
        record.bestDeltaE = 0.6
        record.bestGains = RGBGains(r: 0.99, g: 1, b: 0.86)
        record.outcome = .converged
        return record
    }
}
