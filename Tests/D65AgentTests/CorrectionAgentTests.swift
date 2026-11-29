import D65Agent
import D65Calibration
import D65Core
import D65Display
import Foundation
import XCTest

/// Every test is async: corelibs XCTest on Windows (Swift 6.1) can't call a synchronous test
/// method of a @MainActor test case.
@MainActor
final class CorrectionAgentTests: XCTestCase {
    private let k27 = DisplayInfo(
        id: 2,
        identity: "uuid-1",
        name: "HAN K27",
        isBuiltin: false,
        width: 3_840,
        height: 2_160,
        refreshRate: 60,
    )
    private let directory = FileManager.default
        .temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let platform = FakePlatform()
    private lazy var store = CorrectionStore(url: directory.appendingPathComponent("Corrections.json"))

    // swiftlint:disable:next unneeded_throws_rethrows - overrides a throwing @objc XCTest method
    override func setUp() async throws {
        platform.displays = [k27]
        platform.setReading(.values(["contrast": 50, "preset": 5]), for: k27.id)
    }

    // swiftlint:disable:next unneeded_throws_rethrows - overrides a throwing @objc XCTest method
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testHoldsTheStoredCorrectionWhenItsDisplayIsOnline() async throws {
        let (agent, _) = try startedAgent()
        XCTAssertEqual(agent.rows.map(\.hold), [.held])
        XCTAssertFalse(platform.table(k27.id).isOriginal)
        XCTAssertEqual(agent.heldCount, 1)
        XCTAssertEqual(agent.summary, .holding)
        XCTAssertNil(agent.rows.first?.verdict, "guarded settings are unknown until the first poll")
    }

    func testReconfigurationReassertsWithoutCompounding() async throws {
        let (agent, _) = try startedAgent()
        let table = platform.table(k27.id)
        let corrected = table.table
        table.systemReset()
        agent.displaysReconfigured()
        XCTAssertEqual(table.table.blue, corrected.blue)
        agent.displaysReconfigured()
        XCTAssertEqual(table.table.blue, corrected.blue, "a second reassert must not scale the corrected table again")
    }

    func testADisplayThatLeavesIsForgottenWithoutRestoring() async throws {
        let (agent, _) = try startedAgent()
        let table = platform.table(k27.id)
        let writes = table.writes
        platform.displays = []
        agent.refresh()
        XCTAssertEqual(
            table.writes,
            writes,
            "its table went with the display; writing it would hit whatever has the ID now",
        )
        XCTAssertEqual(agent.rows, [])
        XCTAssertEqual(agent.heldCount, 0)

        table.systemReset()
        platform.displays = [k27]
        agent.refresh()
        XCTAssertEqual(agent.rows.map(\.hold), [.held], "the correction returns with the display")
        XCTAssertFalse(table.isOriginal)
    }

    func testTurningACorrectionOffSurvivesReconfiguration() async throws {
        let (agent, _) = try startedAgent()
        let table = platform.table(k27.id)
        agent.setEnabled(false, for: k27.identity)
        XCTAssertTrue(table.isOriginal)
        XCTAssertEqual(agent.rows.map(\.hold), [.paused])
        agent.displaysReconfigured()
        XCTAssertTrue(table.isOriginal, "a reconfiguration must not turn a paused correction back on")
        agent.setEnabled(true, for: k27.identity)
        XCTAssertFalse(table.isOriginal)
        XCTAssertEqual(agent.rows.map(\.hold), [.held])
    }

    // Readings are set before `start()`, whose own poll then reads the same thing as the awaited one.

    func testPollMarksTheCorrectionStaleWhenContrastChanges() async throws {
        platform.setReading(.values(["contrast": 65, "preset": 5]), for: k27.id)
        let (agent, _) = try startedAgent()
        await agent.pollMonitorSettings()?.value
        XCTAssertEqual(agent.rows.first?.stale, .settingChanged(name: "contrast", calibrated: 50, current: 65))
        XCTAssertEqual(agent.summary, .stale)
        XCTAssertFalse(platform.table(k27.id).isOriginal, "a stale correction is flagged, not removed")
    }

    func testAnUnreachableMonitorIsAnUnverifiedCaution() async throws {
        platform.setReading(.unreachable, for: k27.id)
        let (agent, _) = try startedAgent()
        await agent.pollMonitorSettings()?.value
        XCTAssertNil(agent.rows.first?.stale)
        XCTAssertEqual(agent.rows.first?.caution, "Monitor not answering over DDC")
        XCTAssertEqual(agent.summary, .holding)
    }

    func testCalibrationTakesTheDisplayAndKeepStoresTheResult() async throws {
        let (agent, _) = try startedAgent()
        let table = platform.table(k27.id)
        await agent.prepareForCalibration(identity: k27.identity)
        XCTAssertTrue(table.isOriginal, "the engine must capture the original table, not the held correction")
        XCTAssertTrue(agent.controlsPaused)
        XCTAssertTrue(platform.suspended, "hardware controls stay off the bus during the session")
        agent.refresh()
        XCTAssertTrue(table.isOriginal, "nothing re-holds the display while it is being calibrated")
        XCTAssertNil(agent.pollMonitorSettings(), "the engine owns DDC during the session")

        let result = record(gains: RGBGains(r: 1, g: 0.97, b: 0.9))
        agent.preview(result)
        XCTAssertEqual(agent.rows.map(\.hold), [.previewing])
        let previewed = table.table
        agent.keep(result)
        XCTAssertEqual(store.correction(for: k27.identity, modeSignature: k27.modeSignature)?.gains, result.bestGains)
        XCTAssertEqual(agent.rows.map(\.hold), [.held])
        XCTAssertEqual(table.table.blue, previewed.blue, "keeping promotes the preview without rewriting it")
    }

    func testDiscardDropsThePreviewAndBringsBackTheStoredCorrection() async throws {
        let (agent, _) = try startedAgent()
        let table = platform.table(k27.id)
        let stored = table.table
        await agent.prepareForCalibration(identity: k27.identity)
        agent.preview(record(gains: RGBGains(r: 1, g: 0.97, b: 0.9)))
        XCTAssertNotEqual(table.table.blue, stored.blue)
        await agent.finishCalibration().value
        XCTAssertEqual(table.table.blue, stored.blue)
        XCTAssertEqual(agent.rows.map(\.hold), [.held])
        XCTAssertFalse(agent.controlsPaused)
        XCTAssertFalse(platform.suspended)
    }

    func testWakeHoldsPollsUntilDDCAnswers() async throws {
        let (agent, _) = try startedAgent()
        let wake = agent.systemDidWake()
        XCTAssertEqual(platform.refreshes, 1, "endpoints are looked up again after sleep")
        XCTAssertNil(agent.pollMonitorSettings(), "DDC endpoints need a few seconds after wake")
        await wake.value
        XCTAssertNotNil(agent.pollMonitorSettings())
    }

    func testRefusedHardwareSettingReportsWhatTheMonitorKept() async throws {
        let (agent, _) = try startedAgent()
        platform.setAdjustments(
            [.brightness: DDCValue(current: 50, maximum: 100)],
            failure: .notAccepted(DDCValue(current: 40, maximum: 100)),
        )
        await agent.loadHardwareControls(for: k27)
        XCTAssertEqual(agent.hardwareControls[k27.identity]?.values[.brightness], DDCValue(current: 50, maximum: 100))
        await agent.adjust(.brightness, to: 70, for: k27)
        let controls = try XCTUnwrap(agent.hardwareControls[k27.identity])
        XCTAssertEqual(controls.values[.brightness], DDCValue(current: 40, maximum: 100))
        XCTAssertEqual(controls.message, "The monitor did not accept the brightness setting.")
        XCTAssertFalse(controls.writing)
    }

    func testRemoveCorrectionRestoresAndForgets() async throws {
        let (agent, _) = try startedAgent()
        agent.removeCorrection(for: k27.identity)
        XCTAssertTrue(platform.table(k27.id).isOriginal)
        XCTAssertNil(store.correction(for: k27.identity, modeSignature: k27.modeSignature))
        XCTAssertEqual(agent.rows.map(\.hold), [.inactive])
        XCTAssertEqual(agent.summary, .idle)
    }

    func testReleaseAllRestoresEveryHeldDisplay() async throws {
        let (agent, _) = try startedAgent()
        XCTAssertEqual(agent.releaseAll(), 0)
        XCTAssertTrue(platform.table(k27.id).isOriginal)
        XCTAssertEqual(agent.heldCount, 0)
    }

    /// Windows: the process died holding a correction, and the ramp stayed on the display.
    func testARestartAfterACrashHoldsTheCorrectionOnce() async throws {
        let journalURL = directory.appendingPathComponent("TableJournal.json")
        platform.journal = TableJournal(url: journalURL)
        let (crashed, _) = try startedAgent()
        let table = platform.table(k27.id)
        let corrected = table.table
        _ = crashed // no releaseAll: the process is gone

        platform.journal = TableJournal(url: journalURL)
        let restarted = CorrectionAgent(platform: platform, store: CorrectionStore(url: store.url), clock: FakeClock())
        restarted.start()
        XCTAssertEqual(table.table.blue, corrected.blue, "held once, not on top of the ramp the crashed run left")
        XCTAssertEqual(restarted.releaseAll(), 0)
        XCTAssertTrue(table.isOriginal)
        XCTAssertEqual(platform.journal?.identities, [], "nothing of D65's is left on the display")
    }

    func testShowcaseNeverAsksForATable() async throws {
        let (agent, _) = try startedAgent(holdsDisplays: false)
        XCTAssertEqual(platform.requestedTables, 0)
        XCTAssertEqual(agent.rows.map(\.hold), [.held], "the showcase still shows the stored correction")
        XCTAssertEqual(agent.rows.first?.verdict, .unchanged)
    }

    private func record(gains: RGBGains = RGBGains(r: 0.99, g: 1, b: 0.86)) -> ExperimentRecord {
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
                monitorSettings: ["contrast": 50, "preset": 5],
            ),
            probe: ProbeIdentity(model: "iPhone18,4", build: "t"),
        )
        record.gamma = 2.11
        record.baselineDeltaE = 4.8
        record.bestDeltaE = 0.6
        record.bestGains = gains
        record.outcome = .converged
        return record
    }

    /// An agent with one kept correction for the K27, started.
    private func startedAgent(holdsDisplays: Bool = true) throws -> (CorrectionAgent, FakeClock) {
        let kept = record()
        try store.save(StoredCorrection(record: kept, gains: XCTUnwrap(kept.bestGains)))
        let clock = FakeClock()
        let agent = CorrectionAgent(platform: platform, store: store, clock: clock, holdsDisplays: holdsDisplays)
        agent.start()
        return (agent, clock)
    }
}
