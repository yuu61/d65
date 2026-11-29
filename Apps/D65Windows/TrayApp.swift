#if os(Windows)
import D65Agent
import D65Calibration
import D65Core
import D65Desktop
import D65Display
import D65Host
import D65WindowsRuntime
import Foundation
import Observation
import WinSDK

/// The per-user Run key, which starts the app at sign-in.
enum StartAtSignIn {
    private static let key = "Software\\Microsoft\\Windows\\CurrentVersion\\Run"
    private static let name = "D65"

    static var isEnabled: Bool {
        key.withWide { key in
            name.withWide { name in
                RegGetValueW(Registry.currentUser, key, name, DWORD(0x0000_0002) /* RRF_RT_REG_SZ */, nil, nil, nil)
            }
        } == ERROR_SUCCESS
    }

    static func set(_ enabled: Bool, executable: String) {
        _ = key.withWide { key in
            name.withWide { name in
                if enabled {
                    let value = wide("\"\(executable)\"")
                    return value.withUnsafeBytes { bytes in
                        RegSetKeyValueW(
                            Registry.currentUser,
                            key,
                            name,
                            DWORD(REG_SZ),
                            bytes.baseAddress,
                            DWORD(bytes.count),
                        )
                    }
                }
                return RegDeleteKeyValueW(Registry.currentUser, key, name)
            }
        }
    }
}

/// The Windows shell around `CorrectionAgent`, the counterpart of the Mac's `AgentModel`: a tray
/// icon and its menu, and the window messages that drive the agent. The agent holds each display's
/// kept correction, puts back what an earlier run left on a display (Windows keeps a ramp after the
/// process ends), and is restored on quit, sign-out and shutdown.
@MainActor
final class TrayApp {
    static let shared = TrayApp()

    /// GUID_CONSOLE_DISPLAY_STATE {6FE69556-704A-47A0-8F24-C28D936FDA47}.
    private static let consoleDisplayState = GUID(
        Data1: 0x6FE6_9556,
        Data2: 0x704A,
        Data3: 0x47A0,
        Data4: (0x8F, 0x24, 0xC2, 0x8D, 0x93, 0x6F, 0xDA, 0x47),
    )

    // MARK: Helpers

    nonisolated static var executablePath: String {
        var buffer = [UInt16](repeating: 0, count: 32_768)
        let length = GetModuleFileNameW(nil, &buffer, DWORD(buffer.count))
        return String(decoding: buffer.prefix(Int(length)), as: UTF16.self)
    }

    let log = FileLog(url: AppPaths.log)
    let journal = TableJournal(url: AppPaths.journal)
    /// In the showcase it never writes a ramp, as on the Mac.
    private(set) lazy var agent = CorrectionAgent(
        platform: platform,
        store: CorrectionStore(url: AppPaths.corrections),
        log: log,
        holdsDisplays: Showcase.step == nil,
    )
    let window = MessageWindow()
    private(set) var tray: TrayIcon?
    private(set) var taskbarCreated: UINT = 0
    /// The last console display state Windows reported; nil until the first report, which only
    /// states the current state, right after registering.
    var displayState: UInt8?
    /// The rows as the menu showed them, so a command acts on the display the user saw.
    var menuRows: [DisplayStatus] = []

    private lazy var platform = WindowsAgentPlatform(journal: journal)
    private lazy var flow: SessionFlow = makeFlow()
    private var sessionWindow: SessionWindow?
    private var flyout: FlyoutWindow?
    /// When the flyout last closed: a click on the icon that closed it by taking focus must not reopen it.
    private var flyoutClosedAt = Date.distantPast
    private var powerNotification: HPOWERNOTIFY?
    private var stopped = false

    /// An idle tray app needn't wake 100 times a second; window messages still wake it at once.
    /// A session's network and engine work runs on the main actor too, so it gets 10 ms.
    var loopWaitMilliseconds: DWORD {
        sessionWindow == nil ? 100 : 10
    }

    private var tooltip: String {
        let held = agent.rows.filter { $0.hold == .held }.count
        switch agent.summary {
        case .error:
            return "D65 · " +
                (agent.rows.first { $0.error != nil }.map { "\($0.display.name): \($0.statusLine)" } ?? "error")

        case .stale:
            return "D65 · " + (agent.rows.first { $0.stale != nil }.map { "\($0.display.name) is stale" } ?? "stale")

        case .holding:
            return "D65 · \(held) display\(held == 1 ? "" : "s") corrected"

        case .idle:
            let calibrated = agent.rows.contains { $0.correction != nil }
            return calibrated ? "D65 · corrections off" : "D65 · no display calibrated"
        }
    }

    /// One agent per user session: a second one would capture the first one's ramps as originals.
    static func claimSingleInstance() -> Bool {
        let mutex = "Local\\dev.tinnci.d65.agent".withWide { CreateMutexW(nil, true, $0) }
        return mutex != nil && GetLastError() != DWORD(ERROR_ALREADY_EXISTS)
    }

    func start() {
        if let step = Showcase.step {
            startShowcase(step)
            return
        }
        guard let handle = window.handle else {
            log.log(.fault, .lifecycle, "couldn’t create the message window; quitting")
            exit(1)
        }
        log.lifecycle("D65 for Windows started from \(Self.executablePath); data in \(AppPaths.base.path)")
        taskbarCreated = "TaskbarCreated".withWide { RegisterWindowMessageW($0) }
        window.onMessage = { [weak self] message, wParam, lParam in
            guard let self else {
                return nil
            }
            return receive(message, wParam, lParam)
        }
        tray = TrayIcon(window: handle)
        agent.start()
        refreshTray()
        observeAgent()
        SetTimer(handle, Timer.poll, UINT(CorrectionAgent.pollInterval * 1_000), nil)
        // Monitors going dark and coming back, which the system's own sleep and wake don't cover.
        var settingGUID = Self.consoleDisplayState
        powerNotification = RegisterPowerSettingNotification(
            handle,
            &settingGUID,
            DWORD(0), /* DEVICE_NOTIFY_WINDOW_HANDLE */
        )
    }

    /// Restore every display and remove the icon. Idempotent: quit and end-of-session both call it.
    func stop(_ reason: String) {
        guard !stopped else {
            return
        }
        stopped = true
        let failures = agent.releaseAll()
        tray?.remove()
        if let powerNotification {
            UnregisterPowerSettingNotification(powerNotification)
        }
        log.lifecycle("stopping (\(reason)); \(failures) display(s) could not be restored")
        if failures > 0, reason == "quit" {
            let warning = "D65 couldn’t restore \(failures) display(s). Use Reset Display Colours, or restart, "
                + "to return them to the system’s ramp."
            warning.withWide { text in
                "D65".withWide { title in
                    _ = MessageBoxW(
                        nil,
                        text,
                        title,
                        UINT(MB_ICONWARNING | MB_OK),
                    )
                }
            }
        }
    }

    func quit() {
        sessionWindow?.close()
        stop("quit")
        exit(0)
    }

    // MARK: Flyout

    func toggleFlyout() {
        if let flyout {
            flyout.close()
            return
        }
        guard Date().timeIntervalSince(flyoutClosedAt) > 0.3 else {
            return
        }
        let opened = FlyoutWindow(agent: agent)
        opened.onCalibrate = { [weak self] in
            guard let self else {
                return
            }
            openSession()
        }
        opened.onClosed = { [weak self] in
            guard let self else {
                return
            }
            flyout = nil
            flyoutClosedAt = Date()
        }
        flyout = opened
        var point = POINT()
        GetCursorPos(&point)
        opened.show(near: point)
    }

    func openSession() {
        if let sessionWindow {
            sessionWindow.bringToFront()
            return
        }
        flow.reloadDisplays()
        let session = SessionWindow(flow: flow)
        session.onClosed = { [weak self] in
            guard let self else {
                return
            }
            sessionWindow = nil
        }
        session.onResetColours = { [weak self] in
            guard let self else {
                return
            }
            agent.resetDisplayColours()
        }
        sessionWindow = session
        session.show()
    }

    func refreshTray() {
        tray?.update(summary: agent.summary, tip: tooltip)
    }

    // MARK: Session

    private func makeFlow() -> SessionFlow {
        let agentJournal = journal
        let made = SessionFlow(
            keeper: agent,
            platform: platform,
            spectraStore: PrimarySpectraStore(url: AppPaths.spectra),
            softwareRevision: SoftwareRevision.current,
            log: log,
        ) {
            // Its ramps go through the agent's journal, so a crash mid-session is recovered too.
            CalibrationService.windows(
                recordDirectory: AppPaths.experiments,
                softwareRevision: SoftwareRevision.current,
                journal: agentJournal,
            )
        }
        // Remembered between sessions, as on the Mac.
        made.metric = WhiteErrorMetric(rawValue: UserDefaults.standard.string(forKey: "metric") ?? "") ?? .ciede2000
        made.viewer = Observer(rawValue: UserDefaults.standard.string(forKey: "viewer") ?? "") ?? .cie1931TwoDegree
        made.onCue = { [weak self] cue in
            guard let self else {
                return
            }
            switch cue {
            case .bringToFront:
                sessionWindow?.bringToFront()

            case let .announce(text):
                log.log(.debug, .session, "announce: \(text)")

            case let .placementStarted(displayID):
                sessionWindow?.moveAway(from: displayID)
            }
        }
        return made
    }

    /// The session window alone, in one step with sample state; the agent never starts.
    private func startShowcase(_ step: SessionFlow.Step) {
        flow.reloadDisplays()
        Showcase.fill(flow, step: step)
        let session = SessionWindow(flow: flow)
        session.onClosed = { exit(0) }
        sessionWindow = session
        session.show()
    }

    // MARK: Tray

    private func observeAgent() {
        withObservationTracking {
            _ = agent.rows
        } onChange: {
            onMain {
                Self.shared.refreshTray()
                Self.shared.observeAgent()
            }
        }
    }
}
#endif
