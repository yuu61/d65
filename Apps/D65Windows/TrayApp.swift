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
    // MARK: Window messages

    private enum Timer {
        static let poll: UINT_PTR = 1
        /// A short delay after a display change: drivers may still reset the ramp after announcing it.
        static let settle: UINT_PTR = 2
    }

    // MARK: Menu

    /// Menu command identifiers: fixed ones below 100, then ten per display row.
    private enum Command {
        case toggle(Int)
        case remove(Int)
        case calibrate
        case resetColours
        case openFolder
        case startAtSignIn
        case quit
        case unknown

        static let perRow: UINT = 10

        var rawValue: UINT {
            switch self {
            case .resetColours:
                1

            case .openFolder:
                2

            case .startAtSignIn:
                3

            case .quit:
                4

            case .calibrate:
                5

            case let .toggle(row):
                100 + UINT(row) * Self.perRow

            case let .remove(row):
                101 + UINT(row) * Self.perRow

            case .unknown:
                0
            }
        }

        init(rawValue: UINT) {
            switch rawValue {
            case 1:
                self = .resetColours

            case 2:
                self = .openFolder

            case 3:
                self = .startAtSignIn

            case 4:
                self = .quit

            case 5:
                self = .calibrate

            case 100...:
                let row = Int((rawValue - 100) / Self.perRow)
                switch (rawValue - 100) % Self.perRow {
                case 0:
                    self = .toggle(row)

                case 1:
                    self = .remove(row)

                default:
                    self = .unknown
                }

            default:
                self = .unknown
            }
        }
    }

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

    private let log = FileLog(url: AppPaths.log)
    private let journal = TableJournal(url: AppPaths.journal)
    private lazy var platform = WindowsAgentPlatform(journal: journal)
    /// In the showcase it never writes a ramp, as on the Mac.
    private lazy var agent = CorrectionAgent(
        platform: platform,
        store: CorrectionStore(url: AppPaths.corrections),
        log: log,
        holdsDisplays: Showcase.step == nil,
    )
    private let window = MessageWindow()
    private lazy var flow: SessionFlow = makeFlow()
    private var sessionWindow: SessionWindow?
    private var flyout: FlyoutWindow?
    /// When the flyout last closed: a click on the icon that closed it by taking focus must not reopen it.
    private var flyoutClosedAt = Date.distantPast
    private var tray: TrayIcon?
    private var taskbarCreated: UINT = 0
    private var powerNotification: HPOWERNOTIFY?
    /// The last console display state Windows reported; nil until the first report, which only
    /// states the current state, right after registering.
    private var displayState: UInt8?
    private var stopped = false

    /// The rows as the menu showed them, so a command acts on the display the user saw.
    private var menuRows: [DisplayStatus] = []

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

    private static func shortState(_ row: DisplayStatus) -> String {
        if row.error != nil {
            return "Error"
        }
        guard row.correction != nil else {
            return "Not calibrated"
        }
        if row.stale != nil {
            return "Stale"
        }
        switch row.hold {
        case .held:
            return "Corrected"

        case .previewing:
            return "Previewing"

        case .paused:
            return "Off"

        case .inactive:
            return "Not held"
        }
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
    private func stop(_ reason: String) {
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

    private func quit() {
        sessionWindow?.close()
        stop("quit")
        exit(0)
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

    // MARK: Flyout

    private func toggleFlyout() {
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

    private func openSession() {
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

    private func receive(_ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT? {
        switch message {
        case TrayIcon.callbackMessage:
            // NOTIFYICON_VERSION_4: the event is in the low word of lParam.
            switch UINT(lParam & 0xFFFF) {
            case UINT(WM_CONTEXTMENU):
                showMenu()

            case UINT(WM_USER) /* NIN_SELECT */, UINT(WM_USER + 1) /* NIN_KEYSELECT */:
                toggleFlyout()

            default:
                break
            }
            return 0

        case UINT(WM_COMMAND):
            perform(Command(rawValue: UINT(wParam & 0xFFFF)))
            return 0

        case UINT(WM_TIMER):
            switch UINT_PTR(wParam) {
            case Timer.poll:
                agent.pollMonitorSettings()

            case Timer.settle:
                KillTimer(window.handle, Timer.settle)
                log.log(.info, .display, "display configuration changed; reasserting held corrections")
                agent.displaysReconfigured()

            default:
                break
            }
            return 0

        case UINT(WM_DISPLAYCHANGE):
            SetTimer(window.handle, Timer.settle, 500, nil)
            return 0

        case UINT(WM_POWERBROADCAST):
            handlePower(wParam, lParam)
            return 1

        case UINT(WM_SETTINGCHANGE):
            if
                lParam != 0, let text = UnsafePointer<UInt16>(bitPattern: Int(lParam)),
                String(decodingCString: text, as: UTF16.self) == "ImmersiveColorSet"
            {
                refreshTray() // the taskbar may have switched between light and dark
            }
            return nil

        case UINT(WM_QUERYENDSESSION):
            return 1

        case UINT(WM_ENDSESSION):
            if wParam != 0 {
                stop("the Windows session is ending")
            }
            return 0

        case taskbarCreated where taskbarCreated != 0:
            tray?.show()
            return 0

        default:
            return nil
        }
    }

    private func handlePower(_ wParam: WPARAM, _ lParam: LPARAM) {
        switch Int32(truncatingIfNeeded: wParam) {
        case 0x12 /* PBT_APMRESUMEAUTOMATIC */:
            agent.systemDidWake()
            SetTimer(window.handle, Timer.settle, 500, nil)

        case 0x8013 /* PBT_POWERSETTINGCHANGE */:
            guard
                let setting = UnsafePointer<POWERBROADCAST_SETTING>(bitPattern: Int(lParam)),
                setting.pointee.DataLength >= 1
            else {
                return
            }
            // GUID_CONSOLE_DISPLAY_STATE: 0 off, 1 on, 2 dimmed.
            let state = withUnsafeBytes(of: setting.pointee.Data) { $0[0] }
            defer { displayState = state }
            guard state == 1, let previous = displayState, previous == 0 else {
                return
            }
            log.log(.info, .display, "displays turned back on")
            agent.systemDidWake()
            SetTimer(window.handle, Timer.settle, 500, nil)

        default:
            break
        }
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

    private func refreshTray() {
        tray?.update(summary: agent.summary, tip: tooltip)
    }

    private func showMenu() {
        guard let handle = window.handle, let menu = CreatePopupMenu() else {
            return
        }
        defer { DestroyMenu(menu) }
        menuRows = agent.rows
        for (index, row) in menuRows.enumerated() {
            guard let submenu = CreatePopupMenu() else {
                continue
            }
            add(submenu, row.statusLine, enabled: false)
            if let note = row.note {
                add(submenu, note, enabled: false)
            }
            if row.correction != nil {
                AppendMenuW(submenu, UINT(MF_SEPARATOR), 0, nil)
                add(
                    submenu,
                    "Correction On",
                    command: .toggle(index),
                    checked: row.hold == .held || row.hold == .previewing,
                    enabled: row.hold != .previewing,
                )
                add(submenu, "Remove Stored Correction…", command: .remove(index))
            }
            // The tab right-aligns the short state, like a menu's shortcut column.
            let label = "\(row.display.name)\t\(Self.shortState(row))"
            _ = label.menuText.withWide { AppendMenuW(menu, UINT(MF_POPUP), UINT_PTR(UInt(bitPattern: submenu)), $0) }
        }
        if menuRows.isEmpty {
            add(menu, "No displays", enabled: false)
        }
        AppendMenuW(menu, UINT(MF_SEPARATOR), 0, nil)
        add(menu, "Calibrate Display…", command: .calibrate)
        SetMenuDefaultItem(menu, Command.calibrate.rawValue, 0)
        if menuRows.contains(where: { $0.error != nil }) {
            add(menu, "Reset Display Colours", command: .resetColours)
        }
        add(menu, "Open D65 Folder", command: .openFolder)
        add(menu, "Start at Sign-in", command: .startAtSignIn, checked: StartAtSignIn.isEnabled)
        AppendMenuW(menu, UINT(MF_SEPARATOR), 0, nil)
        add(menu, "Quit D65", command: .quit)

        var point = POINT()
        GetCursorPos(&point)
        // The menu must belong to the foreground window, or it won't close when the user clicks away.
        SetForegroundWindow(handle)
        // TPM_RIGHTBUTTON | TPM_BOTTOMALIGN; the choice arrives as WM_COMMAND.
        TrackPopupMenuEx(menu, UINT(0x0002 | 0x0020), point.x, point.y, handle, nil)
        PostMessageW(handle, UINT(WM_NULL), 0, 0)
    }

    private func add(
        _ menu: HMENU,
        _ text: String,
        command: Command = .unknown,
        checked: Bool = false,
        enabled: Bool = true,
    ) {
        var flags = UINT(MF_STRING)
        if checked {
            flags |= UINT(MF_CHECKED)
        }
        if !enabled {
            flags |= UINT(MF_GRAYED)
        }
        _ = text.menuText.withWide { AppendMenuW(menu, flags, UINT_PTR(command.rawValue), $0) }
    }

    private func perform(_ command: Command) {
        switch command {
        case let .toggle(index):
            guard menuRows.indices.contains(index) else {
                return
            }
            let row = menuRows[index]
            agent.setEnabled(!(row.hold == .held || row.hold == .previewing), for: row.id)

        case let .remove(index):
            guard menuRows.indices.contains(index) else {
                return
            }
            let row = menuRows[index]
            let question = "Remove the stored correction for \(row.display.name)? "
                + "The display goes back to its own colours."
            let answer = question.withWide { text in
                "D65".withWide { title in MessageBoxW(window.handle, text, title, UINT(MB_ICONQUESTION | MB_OKCANCEL)) }
            }
            if answer == IDOK {
                agent.removeCorrection(for: row.id)
            }

        case .calibrate:
            openSession()

        case .resetColours:
            agent.resetDisplayColours()

        case .openFolder:
            try? FileManager.default.createDirectory(at: AppPaths.base, withIntermediateDirectories: true)
            _ = "open".withWide { verb in
                AppPaths.base.path.withWide { path in ShellExecuteW(nil, verb, path, nil, nil, Int32(SW_SHOWNORMAL)) }
            }

        case .startAtSignIn:
            let enable = !StartAtSignIn.isEnabled
            StartAtSignIn.set(enable, executable: Self.executablePath)
            log.lifecycle("start at sign-in is \(StartAtSignIn.isEnabled ? "on" : "off")")

        case .quit:
            quit()

        case .unknown:
            break
        }
    }
}

private extension String {
    /// `&` marks a menu mnemonic; a display name may contain one literally.
    var menuText: String {
        replacingOccurrences(of: "&", with: "&&")
    }
}
#endif
