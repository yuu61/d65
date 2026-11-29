import D65Agent
import D65Calibration
import D65Display
import Foundation

// Fakes for CorrectionAgentTests: the system's transfer tables, a clock and the platform.

/// One display's transfer table, as the system would keep it.
final class FakeTable: TransferTableBackend, @unchecked Sendable {
    let original: DisplayTransferSnapshot
    var table: DisplayTransferSnapshot
    private(set) var writes = 0

    var isOriginal: Bool {
        table.blue == original.blue && table.red == original.red
    }

    init(displayID: UInt32) {
        original = DisplayTransferSnapshot(
            displayID: displayID,
            red: [0, 0.5, 1],
            green: [0, 0.5, 1],
            blue: [0, 0.5, 1],
        )
        table = original
    }

    func probe() -> DisplayTransferSnapshot {
        table
    }

    func restore(_ snapshot: DisplayTransferSnapshot) {
        table = snapshot
        writes += 1
    }

    /// What a display reset or reconnect does to the table.
    func systemReset() {
        table = original
    }
}

@MainActor
final class FakeClock: CalibrationClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)

    func sleep(seconds: Double) async {
        now.addTimeInterval(seconds)
    }
}

final class FakePlatform: AgentPlatform, @unchecked Sendable {
    private struct State {
        var displays: [DisplayInfo] = []
        var readings: [UInt32: MonitorReading] = [:]
        var adjustments: [MonitorAdjustment: DDCValue] = [:]
        var adjustmentFailure: AdjustmentError?
        var suspended = false
        var refreshes = 0
        var resets = 0
        var tables: [UInt32: FakeTable] = [:]
    }

    /// When set, tables are journaled as on Windows, where they outlive the process.
    var journal: TableJournal?

    private let lock = NSLock()
    private var state = State()

    var displays: [DisplayInfo] {
        get { locked { $0.displays } }
        set { locked { $0.displays = newValue } }
    }

    var suspended: Bool {
        locked { $0.suspended }
    }

    var refreshes: Int {
        locked { $0.refreshes }
    }

    var resets: Int {
        locked { $0.resets }
    }

    /// Tables the agent has asked for; a display it never held has none.
    var requestedTables: Int {
        locked { $0.tables.count }
    }

    func setReading(_ reading: MonitorReading, for displayID: UInt32) {
        locked { $0.readings[displayID] = reading }
    }

    func setAdjustments(_ values: [MonitorAdjustment: DDCValue], failure: AdjustmentError?) {
        locked { state in
            state.adjustments = values
            state.adjustmentFailure = failure
        }
    }

    func table(_ displayID: UInt32) -> FakeTable {
        locked { state in
            if let table = state.tables[displayID] {
                return table
            }
            let table = FakeTable(displayID: displayID)
            state.tables[displayID] = table
            return table
        }
    }

    @MainActor
    func onlineDisplays() -> [DisplayInfo] {
        displays
    }

    @MainActor
    func isAwake(displayID _: UInt32) -> Bool {
        true
    }

    @MainActor
    func transferTable(displayID: UInt32) -> any TransferTableBackend {
        guard let journal, let display = displays.first(where: { $0.id == displayID }) else {
            return table(displayID)
        }
        return JournaledTransferTable(table(displayID), identity: display.identity, journal: journal)
    }

    @MainActor
    func recoverLeftoverTables() -> [TableJournal.Recovery] {
        guard let journal else {
            return []
        }
        var tables: [String: FakeTable] = [:]
        for display in displays {
            tables[display.identity] = table(display.id)
        }
        let online = tables
        return journal.recoverLeftovers(online: Array(online.keys)) { online[$0] }
    }

    @MainActor
    func resetSystemColours() {
        let tables = locked { state in
            state.resets += 1
            return Array(state.tables.values)
        }
        for table in tables {
            table.systemReset()
        }
    }

    func monitorReading(displayID: UInt32) -> MonitorReading {
        locked { $0.readings[displayID] ?? .unreachable }
    }

    func refreshMonitorControl() {
        locked { $0.refreshes += 1 }
    }

    func readAdjustments(displayID _: UInt32, identity _: String) async -> [MonitorAdjustment: DDCValue] {
        locked { $0.suspended ? [:] : $0.adjustments }
    }

    func setAdjustment(
        _ control: MonitorAdjustment,
        value: UInt16,
        maximum: UInt16,
        displayID _: UInt32,
        identity _: String,
    ) async throws -> DDCValue {
        try locked { state -> Result<DDCValue, AdjustmentError> in
            if state.suspended {
                return .failure(.unavailable)
            }
            if let failure = state.adjustmentFailure {
                return .failure(failure)
            }
            let accepted = DDCValue(current: value, maximum: maximum)
            state.adjustments[control] = accepted
            return .success(accepted)
        }.get()
    }

    func setAdjustmentsSuspended(_ suspended: Bool) async {
        locked { $0.suspended = suspended }
    }

    private func locked<T>(_ body: (inout State) -> T) -> T {
        lock.withLock { body(&state) }
    }
}
