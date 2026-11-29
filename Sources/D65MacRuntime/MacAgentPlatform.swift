#if os(macOS)
import CoreGraphics
import D65Agent
import D65Display
import os

/// The agent's and the session flow's lines in the unified log, under the same categories the app uses.
public struct UnifiedAgentLog: AgentLog {
    public init() {
        // Nothing to set up: every line goes to one of the shared loggers in `Log`.
    }

    /// The shared logger in `Log` for each of the agent's categories.
    private static func logger(for category: AgentLogCategory) -> Logger {
        switch category {
        case .lifecycle:
            Log.lifecycle

        case .display:
            Log.display

        case .correction:
            Log.correction

        case .ddc:
            Log.ddc

        case .store:
            Log.store

        case .session:
            Log.session

        case .network:
            Log.network
        }
    }

    /// The unified-log type for each of the agent's levels.
    private static func logType(for level: AgentLogLevel) -> OSLogType {
        switch level {
        case .debug:
            .debug

        case .info:
            .info

        case .notice:
            .default

        case .error:
            .error

        case .fault:
            .fault
        }
    }

    public func log(_ level: AgentLogLevel, _ category: AgentLogCategory, _ message: String) {
        let logger = Self.logger(for: category)
        let type = Self.logType(for: level)
        // These messages hold display names, IDs, states and errors only, all public before too.
        logger.log(level: type, "\(message, privacy: .public)")
    }
}

/// The correction agent's view of macOS: displays from AppKit and CoreGraphics, transfer tables
/// through `CGSetDisplayTransferByTable`, and DDC/CI through the shared IOAVService endpoints.
public struct MacAgentPlatform: AgentPlatform {
    private let monitorControl = TrayMonitorControl()

    public init() {
        // Nothing to set up: displays are looked up from the system on every call.
    }

    @MainActor
    public func onlineDisplays() -> [DisplayInfo] {
        DisplayDirectory.online()
    }

    @MainActor
    public func isAwake(displayID: UInt32) -> Bool {
        CGDisplayIsAsleep(displayID) == 0
    }

    @MainActor
    public func transferTable(displayID: UInt32)
        -> any TransferTableBackend
    {
        MacDisplayOutput(displayID: displayID)
    }

    @MainActor
    public func resetSystemColours() {
        CGDisplayRestoreColorSyncSettings()
    }

    public func monitorReading(displayID: UInt32) -> MonitorReading {
        DisplayDirectory
            .monitorReading(displayID: displayID)
    }

    public func refreshMonitorControl() {
        DisplayDirectory.refreshMonitorControl()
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
