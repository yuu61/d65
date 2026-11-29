import D65Agent
import D65Calibration
import D65Core
import D65Desktop
import D65Display
import D65Host
import Foundation
import XCTest

/// What the agent and the probe host were asked to do, in order.
@MainActor
private final class Journal {
    var entries: [String] = []

    func note(_ entry: String) {
        entries.append(entry)
    }
}

@MainActor
private final class FakeKeeper: CorrectionKeeping {
    let journal: Journal
    /// When set, `prepareForCalibration` waits here until the test lets it go.
    var holdPreparation = false

    private var released = false
    private var waiting: CheckedContinuation<Void, Never>?

    init(journal: Journal) {
        self.journal = journal
    }

    func prepareForCalibration(identity: String) async {
        journal.note("agent.prepare \(identity)")
        if holdPreparation, !released {
            await withCheckedContinuation { waiting = $0 }
        }
        journal.note("agent.prepared \(identity)")
    }

    /// Safe to call before the preparation has started waiting: it then doesn't wait at all.
    func releasePreparation() {
        released = true
        waiting?.resume()
        waiting = nil
    }

    func preview(_: ExperimentRecord) {
        journal.note("agent.preview")
    }

    func keep(_: ExperimentRecord) {
        journal.note("agent.keep")
    }

    @discardableResult
    func finishCalibration() -> Task<Void, Never> {
        journal.note("agent.finish")
        return Task {
            // Nothing to resume: this keeper never paused the hardware controls.
        }
    }

    func compare(original: Bool, identity _: String) {
        journal.note("agent.compare \(original)")
    }
}

@MainActor
private final class FakeHost: CalibrationSessionHost {
    let journal: Journal
    var onEvent: ((SessionEvent) -> Void)?
    var showsProgressOnPatches = true

    init(journal: Journal) {
        self.journal = journal
    }

    func start() {
        journal.note("host.start")
    }

    func stop() async {
        journal.note("host.stop")
        await Task.yield()
        journal.note("host.stopped")
    }

    func beginPlacement(displayID: UInt32) {
        journal.note("host.place \(displayID)")
    }

    func endPlacement(closeOverlay _: Bool, announceCancellation _: Bool) {
        journal.note("host.endPlacement")
    }

    func run(configuration: CalibrationConfiguration, displayID: UInt32) {
        journal.note("host.run \(displayID) \(configuration.mode.rawValue)")
    }

    func cancelRun() {
        journal.note("host.cancel")
    }

    func send(_ event: SessionEvent) {
        onEvent?(event)
    }
}

private struct NoTable: TransferTableBackend {
    func probe() -> DisplayTransferSnapshot {
        DisplayTransferSnapshot(displayID: 0, red: [], green: [], blue: [])
    }

    func restore(_: DisplayTransferSnapshot) {
        // There is no table to write.
    }
}

private struct FakePlatform: AgentPlatform {
    let displays: [DisplayInfo]

    @MainActor
    func onlineDisplays() -> [DisplayInfo] {
        displays
    }

    @MainActor
    func isAwake(displayID _: UInt32) -> Bool {
        true
    }

    @MainActor
    func transferTable(displayID _: UInt32) -> any TransferTableBackend {
        NoTable()
    }

    @MainActor
    func resetSystemColours() {
        // Not needed by these tests.
    }

    func monitorReading(displayID _: UInt32) -> MonitorReading {
        .values(["contrast": 50, "preset": nil])
    }

    func refreshMonitorControl() {
        // Not needed by these tests.
    }

    func readAdjustments(displayID _: UInt32, identity _: String) async -> [MonitorAdjustment: DDCValue] {
        [:]
    }

    func setAdjustment(
        _: MonitorAdjustment,
        value _: UInt16,
        maximum _: UInt16,
        displayID _: UInt32,
        identity _: String,
    ) async throws -> DDCValue {
        throw AdjustmentError.unavailable
    }

    func setAdjustmentsSuspended(_: Bool) async {
        // Not needed by these tests.
    }
}

private struct ListenerUnavailable: Error {}

/// Every test is async: corelibs XCTest on Windows (Swift 6.1) can't call a synchronous test
/// method of a @MainActor test case.
@MainActor
final class SessionFlowTests: XCTestCase {
    private let builtin = DisplayInfo(
        id: 1,
        identity: "uuid-builtin",
        name: "Built-in",
        isBuiltin: true,
        width: 3_024,
        height: 1_964,
        refreshRate: 120,
    )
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
    private lazy var journal = Journal()
    private lazy var keeper = FakeKeeper(journal: journal)
    private lazy var host = FakeHost(journal: journal)
    private var cues: [SessionCue] = []

    // swiftlint:disable:next unneeded_throws_rethrows - overrides a throwing @objc XCTest method
    override func setUp() async throws {
        cues = []
    }

    // swiftlint:disable:next unneeded_throws_rethrows - overrides a throwing @objc XCTest method
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testPrefersTheExternalDisplayAndWaitsForTheProbe() async {
        let flow = makeFlow()
        XCTAssertEqual(flow.displays.map(\.id), [2, 1], "external displays first")
        XCTAssertEqual(flow.selected, k27)
        XCTAssertTrue(journal.entries.isEmpty, "nothing listens before the user continues")
        flow.continueFromPrepare()
        XCTAssertEqual(flow.step, .connect)
        XCTAssertEqual(journal.entries, ["host.start"])
        host.send(.probeConnected(ProbeIdentity(model: "iPhone18,4", build: "t")))
        XCTAssertEqual(flow.step, .place)
        XCTAssertEqual(journal.entries.last, "host.place 2")
        XCTAssertEqual(cues, [.placementStarted(displayID: 2)])
    }

    func testAListenerThatCantStartIsANotice() async {
        let flow = makeFlow(serviceFails: true)
        flow.continueFromPrepare()
        XCTAssertEqual(flow.step, .prepare)
        XCTAssertNotNil(flow.notice)
    }

    func testSettledPlacementRunsOnlyAfterTheAgentHandedTheDisplayOver() async {
        let flow = placingFlow()
        journal.entries = []
        host.send(.placement(PlacementReading(state: .settled)))
        XCTAssertEqual(flow.step, .measure)
        await flow.lastStart?.value
        XCTAssertEqual(journal.entries, ["agent.prepare uuid-1", "agent.prepared uuid-1", "host.run 2 calibrate"])

        host.send(.placement(PlacementReading(state: .settled)))
        XCTAssertEqual(journal.entries.count, 3, "a later settled reading doesn't start a second run")
    }

    func testCancellingBeforeTheRunStartsNeverRunsAndReturnsTheDisplay() async {
        let flow = placingFlow()
        keeper.holdPreparation = true
        journal.entries = []
        flow.startNow()
        for _ in 0 ..< 100 where journal.entries.isEmpty {
            await Task.yield()
        }
        XCTAssertEqual(journal.entries, ["agent.prepare uuid-1"])
        flow.back()
        XCTAssertEqual(flow.step, .place)
        keeper.releasePreparation()
        await flow.lastStart?.value
        XCTAssertFalse(journal.entries.contains { $0.hasPrefix("host.run") }, "the run must not start once cancelled")
        XCTAssertTrue(journal.entries.contains("agent.finish"))
    }

    func testCancellingARunningSessionAsksTheEngine() async {
        let flow = placingFlow()
        await flow.startNow()?.value
        flow.back()
        XCTAssertEqual(journal.entries.last, "host.cancel", "the engine restores the display itself")
    }

    func testAKeepableResultIsPreviewed() async {
        let flow = placingFlow()
        await flow.startNow()?.value
        journal.entries = []
        host.send(.finished(record(.converged), saveError: nil))
        XCTAssertEqual(flow.step, .review)
        XCTAssertEqual(flow.summary?.canKeep, true)
        XCTAssertEqual(journal.entries, ["agent.preview"])
        XCTAssertEqual(Array(cues.suffix(2)), [.bringToFront, .announce("White is within tolerance")])
        flow.comparing = true
        XCTAssertEqual(journal.entries.last, "agent.compare true")
        flow.keep()
        XCTAssertEqual(journal.entries.last, "agent.keep")
    }

    func testAResultThatCantBeKeptReturnsTheDisplay() async {
        let flow = placingFlow()
        await flow.startNow()?.value
        journal.entries = []
        host.send(.finished(record(.rejected, gains: .identity), saveError: nil))
        XCTAssertEqual(flow.step, .review)
        XCTAssertEqual(journal.entries, ["agent.finish"], "nothing is previewed")
    }

    func testARunThatFailsToStartReturnsTheDisplay() async {
        let flow = placingFlow()
        await flow.startNow()?.value
        journal.entries = []
        host.send(.runFailed("display changed"))
        XCTAssertEqual(journal.entries, ["agent.finish"])
        XCTAssertEqual(flow.step, .prepare)
        XCTAssertEqual(flow.notice, "display changed")
    }

    func testClosingDropsThePreviewOnlyAfterTheEngineRestored() async {
        let flow = placingFlow()
        await flow.startNow()?.value
        host.send(.finished(record(.converged), saveError: nil))
        journal.entries = []
        await flow.shutdown()
        XCTAssertEqual(
            journal.entries,
            ["agent.compare false", "host.stop", "host.stopped", "agent.finish"],
            "comparison ends first; the preview goes only once the engine has stopped",
        )
        XCTAssertEqual(flow.step, .prepare)
    }

    func testLosingTheProbeWhilePlacingGoesBackToConnect() async {
        let flow = placingFlow()
        host.send(.probeDisconnected)
        XCTAssertEqual(flow.step, .connect)
        XCTAssertNil(flow.probe)
    }

    func testPlacementAndMeasureWording() async {
        let flow = makeFlow()
        flow.showcase(
            step: .place,
            placement: PlacementReading(state: .settling, luminance: 141.9, steadyFraction: 0.6),
        )
        XCTAssertEqual(flow.placementText, "Steady for 0.9 of 1.5 s")
        flow.showcase(step: .measure, patchIndex: 4)
        XCTAssertEqual(flow.measureTitle, "Measuring · 5 of \(flow.patchCount) · \(CalibrationPatch.sequence[4].name)")
        XCTAssertTrue(flow.measureFootnote.hasPrefix("About "))
        flow.showcase(step: .review, record: record(.converged))
        XCTAssertEqual(
            flow.reviewDetail?.hasPrefix("Now showing on HAN K27. "),
            true,
            "a result that can be kept is on the display",
        )
        flow.showcase(step: .review, record: record(.rejected, gains: .identity))
        XCTAssertEqual(flow.reviewDetail?.hasPrefix("Now showing"), false)
    }

    func testViewerOtherThanTheProbesObserverNeedsSpectra() async {
        let flow = makeFlow()
        XCTAssertNotNil(flow.whiteTarget)
        flow.viewer = .cie2015TenDegree
        XCTAssertEqual(flow.targetConfiguration.viewerObserver, .cie2015TenDegree)
        XCTAssertNil(flow.targetConfiguration.primarySpectra, "none imported for this display")
    }

    private func makeFlow(serviceFails: Bool = false) -> SessionFlow {
        let sessionHost = host
        let flow = SessionFlow(
            keeper: keeper,
            platform: FakePlatform(displays: [builtin, k27]),
            spectraStore: PrimarySpectraStore(url: directory.appendingPathComponent("Spectra.json")),
            softwareRevision: "t",
        ) {
            if serviceFails {
                throw ListenerUnavailable()
            }
            return sessionHost
        }
        flow.onCue = { [weak self] in self?.cues.append($0) }
        flow.reloadDisplays()
        return flow
    }

    private func record(
        _ outcome: CalibrationOutcome,
        gains: RGBGains? = RGBGains(r: 1, g: 1, b: 0.86),
    ) -> ExperimentRecord {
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
            ),
            probe: ProbeIdentity(model: "p", build: "b"),
        )
        record.outcome = outcome
        record.baselineDeltaE = 4.8
        record.bestDeltaE = 0.6
        record.bestGains = gains
        return record
    }

    /// A flow with the probe connected and the phone on the outline of the K27.
    private func placingFlow() -> SessionFlow {
        let flow = makeFlow()
        flow.continueFromPrepare()
        host.send(.probeConnected(ProbeIdentity(model: "iPhone18,4", build: "t")))
        return flow
    }
}
