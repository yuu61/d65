import D65Display
import Foundation

public enum AgentLogLevel: Sendable {
    /// Per-poll detail.
    case debug
    /// Context that helps explain a later error.
    case info
    /// Something that happened once and should survive on disk.
    case notice
    /// An operation failed.
    case error
    /// A broken invariant, such as a display left unrestored.
    case fault
}

public enum AgentLogCategory: String, Sendable {
    case lifecycle = "lifecycle"
    case display = "display"
    case correction = "correction"
    case ddc = "ddc"
    case store = "store"
    case session = "session"
    case network = "network"
}

/// Where the desktop host's log lines go: the agent's and the session flow's. Messages hold display
/// names, IDs, states and error codes only, so a platform may record them in full.
public protocol AgentLog: Sendable {
    func log(_ level: AgentLogLevel, _ category: AgentLogCategory, _ message: String)
}

public struct SilentAgentLog: AgentLog {
    public init() {
        // Nothing to configure.
    }

    public func log(_: AgentLogLevel, _: AgentLogCategory, _: String) {
        // Silent: every message is dropped.
    }
}

/// What the correction agent needs from the operating system. Each desktop runtime supplies one;
/// the agent itself holds no platform code.
///
/// Requirements marked `@MainActor` are cheap and called on the main actor. The others may block
/// on DDC/CI for tens to hundreds of milliseconds and are called off it.
public protocol AgentPlatform: Sendable {
    /// Every online display.
    @MainActor
    func onlineDisplays() -> [DisplayInfo]
    /// False while the display sleeps: its DDC endpoint doesn't answer then.
    @MainActor
    func isAwake(displayID: UInt32) -> Bool
    /// The display's transfer table, which a held correction scales.
    @MainActor
    func transferTable(displayID: UInt32) -> any TransferTableBackend
    /// Return every display's colour tables to the system's defaults, for the state where D65 can't
    /// vouch for what is on the display.
    @MainActor
    func resetSystemColours()

    /// Read the settings a correction is guarded against. Blocking.
    func monitorReading(displayID: UInt32) -> MonitorReading
    /// Forget cached DDC endpoints, e.g. after wake, when the system may have rebuilt them.
    func refreshMonitorControl()

    /// Read the hardware controls (brightness, contrast, volume) that answer on this display.
    /// `identity` guards against the ID now belonging to another display. Empty when none answer.
    func readAdjustments(displayID: UInt32, identity: String) async -> [MonitorAdjustment: DDCValue]
    /// Write one control and return what the monitor reports afterwards.
    func setAdjustment(
        _ control: MonitorAdjustment,
        value: UInt16,
        maximum: UInt16,
        displayID: UInt32,
        identity: String,
    ) async throws -> DDCValue
    /// While suspended, reads return nothing and writes fail. Returns after any exchange in flight
    /// has finished, so a session can start measuring once it returns.
    func setAdjustmentsSuspended(_ suspended: Bool) async

    /// Put back any display's original table that an earlier run left on it. Called once, before
    /// the agent holds anything. Only platforms whose tables outlive the process need it (Windows);
    /// on macOS the system reverts them when the process exits.
    @MainActor
    func recoverLeftoverTables() -> [TableJournal.Recovery]
}

@MainActor
public extension AgentPlatform {
    /// Nothing to recover: the default, for platforms where the system reverts a table when the
    /// process exits.
    func recoverLeftoverTables() -> [TableJournal.Recovery] {
        []
    }
}
