import D65Agent
import D65Calibration
import D65Desktop
import D65Display
import D65Host

// Fakes for SessionFlowTests: the agent, the probe host and the platform, all writing to one journal.

/// What the agent and the probe host were asked to do, in order.
@MainActor
final class Journal {
    var entries: [String] = []

    func note(_ entry: String) {
        entries.append(entry)
    }
}

@MainActor
final class FakeHost: CalibrationSessionHost {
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

struct NoTable: TransferTableBackend {
    func probe() -> DisplayTransferSnapshot {
        DisplayTransferSnapshot(displayID: 0, red: [], green: [], blue: [])
    }

    func restore(_: DisplayTransferSnapshot) {
        // There is no table to write.
    }
}

struct FakePlatform: AgentPlatform {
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

struct ListenerUnavailable: Error {}

@MainActor
final class FakeKeeper: CorrectionKeeping {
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
