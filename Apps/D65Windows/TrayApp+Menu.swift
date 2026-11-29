#if os(Windows)
import D65Agent
import D65Desktop
import D65WindowsRuntime
import Foundation
import WinSDK

// MARK: Menu

/// The tray icon's menu: a submenu per display, then the app's commands.
extension TrayApp {
    /// Menu command identifiers: fixed ones below 100, then ten per display row.
    enum Command {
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

    func showMenu() {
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

    func perform(_ command: Command) {
        switch command {
        case let .toggle(index):
            toggleCorrection(at: index)

        case let .remove(index):
            removeCorrection(at: index)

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

    /// Correction On: turn the correction of the display in menu row `index` on or off.
    private func toggleCorrection(at index: Int) {
        guard menuRows.indices.contains(index) else {
            return
        }
        let row = menuRows[index]
        agent.setEnabled(!(row.hold == .held || row.hold == .previewing), for: row.id)
    }

    /// Remove Stored Correction…: ask first, then remove the display's kept correction.
    private func removeCorrection(at index: Int) {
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
    }
}

private extension String {
    /// `&` marks a menu mnemonic; a display name may contain one literally.
    var menuText: String {
        replacingOccurrences(of: "&", with: "&&")
    }
}
#endif
