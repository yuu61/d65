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

    private struct PollTarget: Sendable {
        let identity: String
        let displayID: UInt32
    }

    /// How often, in seconds, the shell should call `pollMonitorSettings()`.
    nonisolated public static let pollInterval: Double = 30
    /// DDC endpoints often answer only a few seconds after wake; polls wait until then.
    nonisolated public static let wakeQuietSeconds: Double = 5

    /// One row per online display: its kept correction, what is on the screen and the guard's verdict.
    public private(set) var rows: [DisplayStatus] = []
    /// Each display's DDC/CI controls as last read or written, by display identity. A display has
    /// no entry until `loadHardwareControls(for:)` has run for it.
    public private(set) var hardwareControls: [String: HardwareControls] = [:]
    /// True from `prepareForCalibration` until the controls are back after `finishCalibration`.
    /// Meanwhile nothing loads or adjusts them: the session owns the DDC/CI bus.
    public private(set) var controlsPaused = false
    /// Changes whenever hardware-control values may be out of date; a UI reloads them on change.
    public private(set) var controlGeneration = UUID()

    /// The kept corrections on disk. `keep` and `removeCorrection` write it.
    public let store: CorrectionStore
    /// False only in the debug showcase: nothing may write a gamma table.
    public let holdsDisplays: Bool

    private let platform: any AgentPlatform
    private let clock: any CalibrationClock
    private let logger: any AgentLog
    @ObservationIgnored private var holds: [String: (displayID: UInt32, hold: CorrectionHold)] = [:]
    @ObservationIgnored private var readings: [String: MonitorReading] = [:]
    @ObservationIgnored private var pollPausedUntil = Date.distantPast
    /// Displays whose correction the user turned off; survives reconfiguration, not relaunch.
    @ObservationIgnored private var userPaused: Set<String> = []
    @ObservationIgnored private var calibrating: String?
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

    private static func describe(_ gains: RGBGains) -> String {
        String(format: "R %.4f G %.4f B %.4f", gains.r, gains.g, gains.b)
    }

    /// Blocking DDC reads, one display after another; runs off the main actor.
    nonisolated private static func read(
        _ targets: [PollTarget],
        from platform: any AgentPlatform,
    ) -> [String: MonitorReading] {
        var results: [String: MonitorReading] = [:]
        for target in targets {
            results[target.identity] = platform.monitorReading(displayID: target.displayID)
        }
        return results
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
        // A display that left or changed ID has lost its table already; forget the hold without restoring.
        for (identity, entry) in holds
            where !online.contains(where: { $0.identity == identity && $0.id == entry.displayID })
        {
            holds[identity] = nil
        }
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
        rows = online.map { display in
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
        logStaleChanges()
    }

    /// Read guarded settings for displays whose correction records any. Skipped during a session
    /// (the engine owns the bus), for sleeping displays, and briefly after wake. The returned task
    /// finishes once the readings are in and the rows are refreshed.
    @discardableResult
    public func pollMonitorSettings() -> Task<Void, Never>? {
        guard calibrating == nil, clock.now >= pollPausedUntil else {
            return nil
        }
        // Plain loops and a static reader rather than closures over `results`: Swift 6.1's
        // ClosureLifetimeFixup pass crashes on the closure form of this function.
        var targets: [PollTarget] = []
        for row in rows {
            guard
                let correction = row.correction, !correction.guardedSettings.isEmpty,
                platform.isAwake(displayID: row.display.id)
            else {
                continue
            }
            targets.append(PollTarget(identity: row.display.identity, displayID: row.display.id))
        }
        guard !targets.isEmpty else {
            return nil
        }
        log(.debug, .ddc, "polling guarded settings on \(targets.count) display(s)")
        let agentPlatform = platform
        return Task.detached(priority: .utility) { [weak self] in
            let results = Self.read(targets, from: agentPlatform)
            await self?.apply(results)
        }
    }

    /// DDC endpoints may have been rebuilt during sleep: forget them, and hold polls until they answer.
    /// The returned task finishes after the first poll once they should.
    @discardableResult
    public func systemDidWake() -> Task<Void, Never> {
        log(
            .notice,
            .lifecycle,
            "system woke; DDC polls wait \(Int(Self.wakeQuietSeconds)) s, \(heldCount) correction(s) held",
        )
        controlGeneration = UUID()
        hardwareControls = [:]
        platform.refreshMonitorControl()
        pollPausedUntil = clock.now.addingTimeInterval(Self.wakeQuietSeconds)
        return Task {
            try? await clock.sleep(seconds: Self.wakeQuietSeconds + 1)
            hardwareControls = [:]
            controlGeneration = UUID()
            await pollMonitorSettings()?.value
        }
    }

    // MARK: Hardware controls

    /// Read the display's DDC/CI controls into `hardwareControls`. It does nothing for a built-in
    /// display, while the controls are paused, or while that display is already being read or
    /// written. A result that arrives after `controlGeneration` has changed is dropped.
    public func loadHardwareControls(for display: DisplayInfo) async {
        guard
            !display.isBuiltin, !controlsPaused,
            hardwareControls[display.identity]?.loading != true,
            hardwareControls[display.identity]?.writing != true
        else {
            return
        }
        let generation = controlGeneration
        hardwareControls[display.identity, default: HardwareControls()].loading = true
        let values = await platform.readAdjustments(displayID: display.id, identity: display.identity)
        guard
            generation == controlGeneration, !controlsPaused,
            rows.contains(where: { $0.display == display })
        else {
            return
        }
        if values.isEmpty {
            log(.info, .ddc, "no DDC/CI controls answered on \(display.name)")
        } else {
            let readout = values.sorted { $0.key.title < $1.key.title }
                .map { "\($0.key.title) \($0.value.current)/\($0.value.maximum)" }
                .joined(separator: ", ")
            log(.info, .ddc, "read \(display.name): \(readout)")
        }
        hardwareControls[display.identity] = HardwareControls(values: values)
    }

    /// Write one control and keep what the monitor reports afterwards; when the write fails, the
    /// display's `HardwareControls.message` says why. The control must have been loaded first, and
    /// nothing is written while the controls are paused or another read or write is running.
    public func adjust(_ control: MonitorAdjustment, to value: UInt16, for display: DisplayInfo) async {
        guard
            holdsDisplays, !controlsPaused,
            var state = hardwareControls[display.identity], !state.writing, !state.loading,
            let previous = state.values[control]
        else {
            return
        }
        let generation = controlGeneration
        state.writing = true
        state.message = nil
        hardwareControls[display.identity] = state
        do {
            let actual = try await platform.setAdjustment(
                control,
                value: value,
                maximum: previous.maximum,
                displayID: display.id,
                identity: display.identity,
            )
            state.values[control] = actual
            log(.notice, .ddc, """
            set \(control.title) on \(display.name) \
            to \(actual.current)/\(actual.maximum) (requested \(value))
            """)
        } catch {
            log(.error, .ddc, """
            \(control.title) write to \(value) on \(display.name) \
            failed: \(String(describing: error))
            """)
            switch error {
            case let AdjustmentError.notAccepted(actual):
                state.values[control] = actual
                state.message = "The monitor did not accept the \(control.title.lowercased()) setting."

            case AdjustmentError.unverified:
                state.values[control] = nil
                state.message = "Couldn’t verify \(control.title.lowercased()). Refresh to read the monitor."

            default:
                state.message = "Couldn’t change \(control.title.lowercased()). "
                    + "Check that DDC/CI is enabled in the monitor’s menu."
            }
        }
        guard
            generation == controlGeneration, !controlsPaused,
            rows.contains(where: { $0.display == display })
        else {
            return
        }
        state.writing = false
        hardwareControls[display.identity] = state
        // Contrast is a guarded calibration setting; reflect the new verdict immediately.
        if control == .contrast {
            pollMonitorSettings()
        }
    }

    // MARK: User actions

    /// Turn a display's held correction off or back on. Off shows the original table and keeps the
    /// stored correction. The choice isn't saved: after a relaunch the correction is held again.
    public func setEnabled(_ enabled: Bool, for identity: String) {
        guard let entry = holds[identity] else {
            refresh()
            return
        }
        do {
            try entry.hold.setPaused(!enabled)
            if enabled {
                userPaused.remove(identity)
            } else {
                userPaused.insert(identity)
            }
            log(.notice, .correction, "correction on \(name(of: identity)) turned \(enabled ? "on" : "off")")
            setError(nil, for: identity)
        } catch { setError("Couldn’t change the correction: \(error)", for: identity) }
        refresh()
    }

    /// Show the original table while comparing, without changing the stored state.
    public func compare(original: Bool, identity: String) {
        try? holds[identity]?.hold.showOriginal(original)
    }

    /// Restore the display's original table and delete every correction stored for it.
    public func removeCorrection(for identity: String) {
        let name = name(of: identity)
        try? holds[identity]?.hold.release()
        holds[identity] = nil
        userPaused.remove(identity)
        do {
            try store.remove(displayIdentity: identity)
            log(.notice, .correction, "removed the stored correction for \(name)")
        } catch {
            log(.error, .store, "couldn’t remove the correction for \(name): \(String(describing: error))")
        }
        refresh()
    }

    /// Reset the system colour tables, for the one state where D65 can't vouch for the display.
    public func resetDisplayColours() {
        log(
            .notice,
            .correction,
            "resetting the system colour tables on every display; releasing \(holds.count) hold(s)",
        )
        for entry in holds.values {
            try? entry.hold.release()
        }
        holds.removeAll()
        platform.resetSystemColours()
        for index in rows.indices {
            rows[index].error = nil
        }
        refresh()
    }

    // MARK: Session hand-off

    /// The engine must capture the display's original table, so any held correction steps aside,
    /// and the hardware controls finish what they are doing and stay off the bus.
    public func prepareForCalibration(identity: String) async {
        calibrating = identity
        controlsPaused = true
        controlGeneration = UUID()
        // Await the worker so an already-running adjustment finishes before patch measurement.
        await platform.setAdjustmentsSuspended(true)
        guard calibrating == identity, !Task.isCancelled else {
            return
        }
        if holds[identity] != nil {
            log(.info, .correction, "released the correction on \(name(of: identity)) for calibration")
        }
        try? holds[identity]?.hold.release()
        holds[identity] = nil
        refresh()
    }

    /// Put a session's best result on the display while the user reviews it.
    public func preview(_ record: ExperimentRecord) {
        guard
            let gains = record.bestGains,
            let display = rows.first(where: { $0.id == record.display.identity })?.display
        else {
            return
        }
        do { try hold(for: display).preview(gains, gamma: record.gamma) } catch { setError(
            "Couldn’t preview the correction: \(error)",
            for: display.identity,
        ) }
        refresh()
    }

    /// Store a session's best result and keep holding it.
    public func keep(_ record: ExperimentRecord) {
        guard let gains = record.bestGains else {
            return
        }
        do {
            try store.save(StoredCorrection(record: record, gains: gains))
            holds[record.display.identity]?.hold.keep()
            userPaused.remove(record.display.identity)
            log(.notice, .correction, """
            kept correction for \(record.display.name) from session \(record.id.uuidString): \
            gains \(Self.describe(gains))
            """)
        } catch { setError("Couldn’t save the correction: \(error)", for: record.display.identity) }
        finishCalibration()
    }

    /// Drop any preview and return the display to its stored correction, if it has one. The returned
    /// task finishes once the hardware controls are back, unless another session started first.
    @discardableResult
    public func finishCalibration() -> Task<Void, Never> {
        if let identity = calibrating, holds[identity]?.hold.state == .previewing {
            try? holds[identity]?.hold.release()
            holds[identity] = nil
        }
        calibrating = nil
        hardwareControls = [:]
        controlGeneration = UUID()
        let resume = Task {
            guard calibrating == nil else {
                return
            }
            await platform.setAdjustmentsSuspended(false)
            guard calibrating == nil else {
                return
            }
            controlsPaused = false
            controlGeneration = UUID()
        }
        readings.removeAll()
        refresh()
        pollMonitorSettings()
        return resume
    }

    /// Restore every held display, e.g. before quitting. Returns how many could not be restored.
    @discardableResult
    public func releaseAll() -> Int {
        var failures = 0
        for (identity, entry) in holds {
            do { try entry.hold.release() } catch {
                failures += 1
                log(.error, .correction, "couldn’t restore \(name(of: identity)): \(String(describing: error))")
            }
        }
        holds.removeAll()
        return failures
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

    private func apply(_ results: [String: MonitorReading]) {
        readings.merge(results) { $1 }
        refresh()
    }

    private func hold(for display: DisplayInfo) -> CorrectionHold {
        precondition(holdsDisplays, "the showcase must never hold a display")
        if let entry = holds[display.identity], entry.displayID == display.id {
            return entry.hold
        }
        let hold = CorrectionHold(backend: platform.transferTable(displayID: display.id))
        holds[display.identity] = (display.id, hold)
        return hold
    }

    private func setError(_ text: String?, for identity: String) {
        if let text {
            log(.error, .correction, "\(name(of: identity)): \(text)")
        }
        if let index = rows.firstIndex(where: { $0.id == identity }) {
            rows[index].error = text
        }
    }

    private func name(of identity: String) -> String {
        rows.first { $0.id == identity }?.display.name ?? identity
    }

    private func log(_ level: AgentLogLevel, _ category: AgentLogCategory, _ message: String) {
        logger.log(level, category, message)
    }
}
