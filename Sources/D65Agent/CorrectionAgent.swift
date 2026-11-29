import D65Calibration
import D65Core
import D65Display
import Foundation
import Observation

/// One online display as the agent sees it: its kept correction, what is on the screen, and
/// whether the monitor still matches the state the correction was measured in.
public struct DisplayStatus: Identifiable, Equatable, Sendable {
    public let display: DisplayInfo
    public var correction: StoredCorrection?
    public var hold: CorrectionHold.State
    /// Nil until the first poll has read the monitor.
    public var verdict: GuardVerdict?
    public var error: String?

    public var id: String {
        display.identity
    }

    public var stale: StaleReason? {
        if case let .changed(reason)? = verdict {
            reason
        } else {
            nil
        }
    }

    public var unverified: String? {
        if case let .unverified(reason)? = verdict {
            reason
        } else {
            nil
        }
    }

    /// Why the guard can't confirm a held correction's monitor settings, when that is the only concern.
    public var caution: String? {
        guard error == nil, stale == nil, hold == .held, let unverified else {
            return nil
        }
        return unverified
    }

    public init(
        display: DisplayInfo,
        correction: StoredCorrection?,
        hold: CorrectionHold.State,
        verdict: GuardVerdict?,
        error: String?,
    ) {
        self.display = display
        self.correction = correction
        self.hold = hold
        self.verdict = verdict
        self.error = error
    }
}

/// The agent's state across every display, for a menu-bar or tray icon.
public enum AgentSummary: Sendable, Equatable {
    case error, stale, holding, idle
}

/// The long-lived half of D65: holds each display's kept correction for as long as the process
/// runs, reapplies it when a display returns, and flags it when the monitor's state no longer
/// matches. It also owns the DDC/CI hardware controls, so they can step aside during a session.
///
/// The platform shell drives it: it calls `start()` once, `displaysReconfigured()` when the display
/// configuration changes, `systemDidWake()` after sleep, and `pollMonitorSettings()` every
/// `pollInterval` seconds.
@MainActor
@Observable
public final class CorrectionAgent {
    public struct HardwareControls: Sendable, Equatable {
        public var values: [MonitorAdjustment: DDCValue] = [:]
        public var loading = false
        public var writing = false
        public var message: String?

        public init(values: [MonitorAdjustment: DDCValue] = [:]) {
            self.values = values
        }
    }

    /// How often, in seconds, the shell should call `pollMonitorSettings()`.
    nonisolated public static let pollInterval: Double = 30
    /// DDC endpoints often answer only a few seconds after wake; polls wait until then.
    nonisolated public static let wakeQuietSeconds: Double = 5

    /// One row per online display: its kept correction, what is on the screen and the guard's verdict.
    public internal(set) var rows: [DisplayStatus] = []
    /// Each display's DDC/CI controls as last read or written, by display identity. A display has
    /// no entry until `loadHardwareControls(for:)` has run for it.
    public internal(set) var hardwareControls: [String: HardwareControls] = [:]
    /// True from `prepareForCalibration` until the controls are back after `finishCalibration`.
    /// Meanwhile nothing loads or adjusts them: the session owns the DDC/CI bus.
    public internal(set) var controlsPaused = false
    /// Changes whenever hardware-control values may be out of date; a UI reloads them on change.
    public internal(set) var controlGeneration = UUID()

    /// The kept corrections on disk. `keep` and `removeCorrection` write it.
    public let store: CorrectionStore
    /// False only in the debug showcase: nothing may write a gamma table.
    public let holdsDisplays: Bool

    let platform: any AgentPlatform
    let clock: any CalibrationClock
    @ObservationIgnored var holds: [String: (displayID: UInt32, hold: CorrectionHold)] = [:]
    @ObservationIgnored var readings: [String: MonitorReading] = [:]
    @ObservationIgnored var pollPausedUntil = Date.distantPast
    /// Displays whose correction the user turned off; survives reconfiguration, not relaunch.
    @ObservationIgnored var userPaused: Set<String> = []
    @ObservationIgnored var calibrating: String?

    private let logger: any AgentLog
    /// The last stale reason logged per display, so the log records changes rather than every poll.
    @ObservationIgnored private var loggedStale: [String: String] = [:]

    /// Displays whose correction is on the screen right now (held or previewed).
    public var heldCount: Int {
        holds.values.filter { $0.hold.state == .held || $0.hold.state == .previewing }.count
    }

    /// The most serious state among the rows: an error, else a held correction that is stale, else
    /// a held correction, else idle.
    public var summary: AgentSummary {
        if rows.contains(where: { $0.error != nil }) {
            return .error
        }
        if rows.contains(where: { $0.stale != nil && $0.hold == .held }) {
            return .stale
        }
        return rows.contains { $0.hold == .held } ? .holding : .idle
    }

    /// `holdsDisplays: false` reads the store and the monitors but never writes a gamma table
    /// (used by the debug showcase, which may run beside the real agent).
    public init(
        platform: any AgentPlatform,
        store: CorrectionStore,
        clock: any CalibrationClock = SystemCalibrationClock(),
        log: any AgentLog = SilentAgentLog(),
        holdsDisplays: Bool = true,
    ) {
        self.platform = platform
        self.store = store
        self.clock = clock
        logger = log
        self.holdsDisplays = holdsDisplays
    }

    static func describe(_ gains: RGBGains) -> String {
        String(format: "R %.4f G %.4f B %.4f", gains.r, gains.g, gains.b)
    }

    /// Hold every stored correction and take the first reading of the monitors.
    public func start() {
        guard holdsDisplays else {
            rows = platform.onlineDisplays().map { display in
                let correction = store.correction(for: display.identity, modeSignature: display.modeSignature)
                let verdict = correction.map { stored in
                    stored.check(
                        modeSignature: display.modeSignature,
                        monitor: platform.monitorReading(displayID: display.id),
                    )
                }
                return DisplayStatus(
                    display: display,
                    correction: correction,
                    hold: correction == nil ? .inactive : .held,
                    verdict: verdict,
                    error: nil,
                )
            }
            return
        }
        // Before anything is held: a table an earlier run left behind must not be captured as the original.
        for recovery in platform.recoverLeftoverTables() {
            switch recovery {
            case let .restored(identity):
                log(.notice, .correction, "restored the original table an earlier run left on \(identity)")

            case let .superseded(identity):
                log(.info, .correction, "an earlier run's table on \(identity) was already replaced; record dropped")
            }
        }
        refresh()
        pollMonitorSettings()
    }

    // MARK: Display changes

    /// The system may have reset held tables while reconfiguring, so they are written again.
    public func displaysReconfigured() {
        refresh(reapply: true)
    }

    /// `reapply` rewrites held tables; only display reconfiguration needs that.
    public func refresh(reapply: Bool = false) {
        guard holdsDisplays else {
            return
        }
        let online = platform.onlineDisplays()
        if Set(online) != Set(rows.map(\.display)) {
            displaysChanged(to: online)
        }
        forgetDepartedHolds(online: online)
        holdStoredCorrections(on: online, reapply: reapply)
        rows = statusRows(for: online)
        logStaleChanges()
    }

    func hold(for display: DisplayInfo) -> CorrectionHold {
        precondition(holdsDisplays, "the showcase must never hold a display")
        if let entry = holds[display.identity], entry.displayID == display.id {
            return entry.hold
        }
        let hold = CorrectionHold(backend: platform.transferTable(displayID: display.id))
        holds[display.identity] = (display.id, hold)
        return hold
    }

    func setError(_ text: String?, for identity: String) {
        if let text {
            log(.error, .correction, "\(name(of: identity)): \(text)")
        }
        if let index = rows.firstIndex(where: { $0.id == identity }) {
            rows[index].error = text
        }
    }

    func name(of identity: String) -> String {
        rows.first { $0.id == identity }?.display.name ?? identity
    }

    func log(_ level: AgentLogLevel, _ category: AgentLogCategory, _ message: String) {
        logger.log(level, category, message)
    }

    /// The online displays are not the ones in the rows: the hardware controls are dropped, and each
    /// display that came or went is logged.
    private func displaysChanged(to online: [DisplayInfo]) {
        controlGeneration = UUID()
        hardwareControls = [:]
        for display in online where !rows.contains(where: { $0.display == display }) {
            let builtin = display.isBuiltin ? ", built-in" : ""
            log(.notice, .display, """
            display online: \(display.name) [\(display.id)] \
            \(display.width)×\(display.height) @ \(Int(display.refreshRate.rounded())) Hz\(builtin)
            """)
        }
        for row in rows where !online.contains(row.display) {
            log(.notice, .display, "display offline: \(row.display.name) [\(row.display.id)]")
        }
    }

    /// A display that left or changed ID has lost its table already; forget the hold without restoring.
    private func forgetDepartedHolds(online: [DisplayInfo]) {
        for (identity, entry) in holds
            where !online.contains(where: { $0.identity == identity && $0.id == entry.displayID })
        {
            holds[identity] = nil
        }
    }

    /// Put each online display's stored correction on it, except on the display being calibrated, a
    /// display the user turned off and a display showing a preview. `reapply` writes a correction that
    /// is already held again. A failed write sets the row's error.
    private func holdStoredCorrections(on online: [DisplayInfo], reapply: Bool) {
        for display in online where display.identity != calibrating {
            guard let correction = store.correction(for: display.identity, modeSignature: display.modeSignature)
            else {
                continue
            }
            let hold = self.hold(for: display)
            do {
                if userPaused.contains(display.identity) {
                    continue
                }
                if hold.gains == correction.gains, hold.state == .held {
                    if reapply {
                        try hold.reassert()
                        log(.info, .correction, "reasserted correction on \(display.name) after reconfiguration")
                    }
                } else if hold.state != .previewing, hold.state != .paused {
                    try hold.hold(correction.gains, gamma: correction.gamma)
                    log(.notice, .correction, """
                    holding correction on \(display.name): \
                    gains \(Self.describe(correction.gains)), gamma \(String(format: "%.3f", correction.gamma))
                    """)
                }
            } catch { setError("Couldn’t apply the correction: \(error)", for: display.identity) }
        }
    }

    /// One row per online display, external displays first; a row keeps the error it had.
    private func statusRows(for online: [DisplayInfo]) -> [DisplayStatus] {
        online.map { display in
            let correction = store.correction(for: display.identity, modeSignature: display.modeSignature)
            // Mode is known without DDC, so a mode change shows before the first poll.
            let verdict = correction.flatMap { correction -> GuardVerdict? in
                if let reading = readings[display.identity] {
                    return correction.check(modeSignature: display.modeSignature, monitor: reading)
                }
                let modeOnly = correction.check(modeSignature: display.modeSignature, monitor: .values([:]))
                if case .changed = modeOnly {
                    return modeOnly
                }
                return correction.guardedSettings.isEmpty ? .unguarded : nil
            }
            return DisplayStatus(
                display: display,
                correction: correction,
                hold: holds[display.identity]?.hold.state ?? .inactive,
                verdict: verdict,
                error: rows.first { $0.id == display.identity }?.error,
            )
        }
        .sorted { !$0.display.isBuiltin && $1.display.isBuiltin }
    }

    /// One line when a correction becomes stale, changes reason, or matches the monitor again.
    private func logStaleChanges() {
        for row in rows where row.correction != nil {
            let reason = row.stale?.description
            guard loggedStale[row.id] != reason else {
                continue
            }
            if let reason {
                log(.notice, .correction, "correction on \(row.display.name) is stale: \(reason)")
            } else if loggedStale[row.id] != nil {
                log(.notice, .correction, "correction on \(row.display.name) matches the monitor again")
            }
            loggedStale[row.id] = reason
        }
    }
}
