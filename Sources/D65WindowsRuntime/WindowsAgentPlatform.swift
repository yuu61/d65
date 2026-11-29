#if os(Windows)
import D65Agent
import D65Display
import Foundation

/// The transfer table of a display that has gone or can't be identified: every access fails, so
/// the agent reports an error instead of writing to whatever has the ID now.
struct DisplayGone: TransferTableBackend {
    let displayID: UInt32

    func probe() throws -> DisplayTransferSnapshot {
        throw WindowsGammaError.noDeviceContext("display \(displayID)")
    }

    func restore(_: DisplayTransferSnapshot) throws {
        throw WindowsGammaError.noDeviceContext("display \(displayID)")
    }
}

/// Keeps blocking DDC/CI exchanges off the main actor and drains them before a session starts,
/// like the Mac's `TrayMonitorControl`.
public actor WindowsTrayMonitorControl {
    private var suspended = false

    /// A control that answers until `setSuspended(true)`.
    public init() {
        // Nothing to set up: a monitor is opened for each exchange.
    }

    /// While suspended, `read` returns nothing and `set` throws. An actor runs one call at a time,
    /// so this returns only after an exchange already in flight has finished.
    public func setSuspended(_ value: Bool) {
        suspended = value
    }

    /// The current value and range of every hardware control the monitor answers for. Empty while
    /// suspended, when `displayID` no longer names the display with `identity`, and when nothing
    /// answers. Blocks on DDC/CI.
    public func read(displayID: UInt32, identity: String) -> [MonitorAdjustment: DDCValue] {
        guard !suspended, let monitor = monitor(displayID, identity: identity) else {
            return [:]
        }
        var values: [MonitorAdjustment: DDCValue] = [:]
        for control in MonitorAdjustment.allCases {
            values[control] = control.read { monitor.read($0) }
        }
        return values
    }

    /// Writes one control and returns what the monitor reports afterwards. Throws an
    /// `AdjustmentError` while suspended, when `displayID` no longer names the display with
    /// `identity`, and when the monitor did not take the value. Blocks on DDC/CI.
    public func set(
        _ control: MonitorAdjustment,
        value: UInt16,
        maximum: UInt16,
        displayID: UInt32,
        identity: String,
    ) throws -> DDCValue {
        guard
            !suspended,
            let monitor = monitor(displayID, identity: identity)
        else {
            throw AdjustmentError.unavailable
        }
        return try control.set(
            value,
            maximum: maximum,
            write: { monitor.write($0, value: $1) },
            read: { monitor.read($0) },
        )
    }

    /// The monitor behind `displayID`, only while that ID still names the display with `identity`.
    private func monitor(_ displayID: UInt32, identity: String) -> WindowsMonitorControl? {
        guard
            let display = WindowsDisplayDirectory.display(id: displayID),
            display.identity == identity
        else {
            return nil
        }
        return WindowsMonitorControl(display: display)
    }
}

/// The correction agent's view of Windows: displays from the display configuration API, GDI gamma
/// ramps, and DDC/CI through dxva2.
///
/// Windows keeps a ramp after the process ends, so every ramp the agent writes goes through
/// `journal`, and `recoverLeftoverTables` puts back what an earlier run left behind. Pass the same
/// journal to `CalibrationService.windows(…)` so a session's ramps are recorded too.
public struct WindowsAgentPlatform: AgentPlatform {
    public let journal: TableJournal

    private let monitorControl = WindowsTrayMonitorControl()

    public init(journal: TableJournal) {
        self.journal = journal
    }

    /// Displays with a stable identity only: one Windows names only by `\\.\DISPLAYn` could be a
    /// different monitor after a reconnect, so no correction may be stored or held under it.
    @MainActor
    public func onlineDisplays() -> [DisplayInfo] {
        WindowsDisplayDirectory.online().filter(\.isIdentityStable).map(\.info)
    }

    /// Windows has no cheap per-monitor sleep state; a sleeping monitor reads as unreachable,
    /// which the guard reports as unverified rather than stale.
    @MainActor
    public func isAwake(displayID _: UInt32) -> Bool {
        true
    }

    @MainActor
    public func transferTable(displayID: UInt32) -> any TransferTableBackend {
        guard let display = WindowsDisplayDirectory.display(id: displayID), display.isIdentityStable else {
            return DisplayGone(displayID: displayID)
        }
        return JournaledTransferTable(
            WindowsGammaBackend(display: display),
            identity: display.identity,
            journal: journal,
        )
    }

    /// A linear ramp on every display: Windows' own default when no calibration is loaded.
    @MainActor
    public func resetSystemColours() {
        let neutral = (0 ..< 256).map { Double($0) / 255 }
        for display in WindowsDisplayDirectory.online() {
            let ramp = DisplayTransferSnapshot(displayID: display.id, red: neutral, green: neutral, blue: neutral)
            try? WindowsGammaBackend(display: display).restore(ramp)
            try? journal.clear(identity: display.identity)
        }
    }

    @MainActor
    public func recoverLeftoverTables() -> [TableJournal.Recovery] {
        var ramps: [String: WindowsGammaBackend] = [:]
        for display in WindowsDisplayDirectory.online() where display.isIdentityStable {
            ramps[display.identity] = WindowsGammaBackend(display: display)
        }
        let online = ramps
        return journal.recoverLeftovers(online: Array(online.keys)) { online[$0] }
    }

    public func monitorReading(displayID: UInt32) -> MonitorReading {
        guard
            let display = WindowsDisplayDirectory.display(id: displayID),
            let monitor = WindowsMonitorControl(display: display)
        else {
            return .unreachable
        }
        var values: [String: UInt16?] = [:]
        for (name, code) in MCCS.guardedSettings {
            values[name] = .some(monitor.read(code)?.current)
        }
        // A monitor that answered nothing at all is unreachable, not merely missing settings.
        return values.values.allSatisfy { $0 == nil } ? .unreachable : .values(values)
    }

    /// Physical monitor handles are opened for each exchange, so there is nothing cached to forget.
    public func refreshMonitorControl() {
        // Nothing is cached, so there is nothing to refresh.
    }

    public func readAdjustments(displayID: UInt32, identity: String) async -> [MonitorAdjustment: DDCValue] {
        await monitorControl.read(displayID: displayID, identity: identity)
    }

    public func setAdjustment(
        _ control: MonitorAdjustment,
        value: UInt16,
        maximum: UInt16,
        displayID: UInt32,
        identity: String,
    ) async throws -> DDCValue {
        try await monitorControl.set(control, value: value, maximum: maximum, displayID: displayID, identity: identity)
    }

    public func setAdjustmentsSuspended(_ suspended: Bool) async {
        await monitorControl.setSuspended(suspended)
    }
}
#endif
