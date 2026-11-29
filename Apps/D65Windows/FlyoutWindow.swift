#if os(Windows)
import D65Agent
import D65Desktop
import D65Display
import D65WindowsRuntime
import Foundation
import Observation
import WinSDK

/// What a left click on the tray icon opens, the counterpart of the Mac's menu-bar popover: each
/// display's correction and its DDC/CI hardware controls. It sits at the edge of the work area by
/// the icon and closes when it loses focus or on Esc.
@MainActor
final class FlyoutWindow {
    private static let width: Int32 = 360
    private static let calibrate: Int32 = 10

    private static var windows: [UInt: FlyoutWindow] = [:]
    private static let className: UnsafeMutablePointer<UInt16> = {
        let name = wide("D65Flyout")
        let pointer = UnsafeMutablePointer<UInt16>.allocate(capacity: name.count)
        pointer.initialize(from: name, count: name.count)
        return pointer
    }()

    private static var registered = false
    /// WS_POPUP | WS_BORDER; WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_CONTROLPARENT.
    private static let style = DWORD(0x8000_0000 | 0x0080_0000), exStyle = DWORD(0x80 | 0x8 | 0x0001_0000)

    var onCalibrate: (() -> Void)?
    var onClosed: (() -> Void)?
    private(set) var handle: HWND?

    private let agent: CorrectionAgent
    private var view: PageView?
    private var anchor = POINT()
    /// The rows as the page shows them, so a control acts on the display the user saw.
    private var shownRows: [DisplayStatus] = []
    private var loadedGeneration: Foundation.UUID?
    private var closing = false

    init(agent: CorrectionAgent) {
        self.agent = agent
    }

    // MARK: Page

    private static func base(_ row: Int) -> Int32 {
        1_000 + Int32(row) * 10
    }

    private static func registerClass() {
        guard !registered else {
            return
        }
        registered = true
        var windowClass = WNDCLASSEXW()
        windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        windowClass.style = UINT(0x0002_0000) // CS_DROPSHADOW
        windowClass.lpfnWndProc = { window, message, wParam, lParam in
            guard let window else {
                return 0
            }
            return MainActor.assumeIsolated {
                // swiftlint:disable:next prefer_self_in_static_references - a C function pointer cannot capture Self
                FlyoutWindow.windows[UInt(bitPattern: window)]?.receive(message, wParam, lParam)
                    ?? DefWindowProcW(window, message, wParam, lParam)
            }
        }
        windowClass.hInstance = GetModuleHandleW(nil)
        windowClass.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32_512) /* IDC_ARROW */ )
        windowClass.hbrBackground = GetSysColorBrush(Int32(COLOR_WINDOW))
        windowClass.lpszClassName = UnsafePointer(className)
        RegisterClassExW(&windowClass)
    }

    // MARK: Window

    /// Open by the tray icon, at `point` (the click).
    func show(near point: POINT) {
        anchor = point
        if handle == nil {
            create()
        }
        guard let handle else {
            return
        }
        render()
        ShowWindow(handle, Int32(SW_SHOWNORMAL))
        SetForegroundWindow(handle)
    }

    func close() {
        guard !closing else {
            return
        }
        closing = true
        view?.destroy()
        view = nil
        if let handle {
            WindowsHost.dialogWindows.remove(UInt(bitPattern: handle))
            Self.windows[UInt(bitPattern: handle)] = nil
            DestroyWindow(handle)
        }
        handle = nil
        onClosed?()
    }

    private func makePage() -> PageView.Page {
        var rows: [PageView.Row] = []
        let displays = agent.rows
        for (index, row) in displays.enumerated() {
            let base = Self.base(index)
            rows.append(.text(row.display.name, .strong))
            rows.append(.text(row.statusLine, row.error != nil ? .warning : .secondary))
            if let note = row.note {
                rows.append(.text(note, .warning))
            }
            if row.correction != nil {
                rows.append(.check(
                    id: base,
                    title: "Correction on",
                    checked: row.hold == .held || row.hold == .previewing,
                    enabled: row.hold != .previewing,
                ))
            }
            guard !row.display.isBuiltin else {
                continue
            }
            if agent.controlsPaused {
                rows.append(.text("Monitor controls pause during calibration.", .secondary))
                continue
            }
            let state = agent.hardwareControls[row.id]
            if state == nil || (state?.loading == true && state?.values.isEmpty == true) {
                rows.append(.text("Reading monitor controls…", .secondary))
            } else if let state, state.values.isEmpty {
                rows.append(.text("No monitor controls answered. Enable DDC/CI in the monitor’s menu.", .secondary))
            } else if let state {
                for (offset, control) in MonitorAdjustment.allCases.enumerated() {
                    guard let value = state.values[control] else {
                        continue
                    }
                    rows.append(.slider(PageView.Slider(
                        id: base + 1 + Int32(offset),
                        label: control.title,
                        maximum: Int(value.maximum),
                        position: Int(value.current),
                        enabled: !state.writing,
                    )))
                }
            }
            if let message = state?.message {
                rows.append(.text(message, .warning))
            }
        }
        if displays.isEmpty {
            rows.append(.text("No displays", .secondary))
        }
        return PageView.Page(
            rows: rows,
            buttons: [PageView.Button(id: Self.calibrate, title: "Calibrate Display…", isDefault: true)],
        )
    }

    private func create() {
        Self.registerClass()
        handle = "D65".withWide { title in
            CreateWindowExW(
                Self.exStyle,
                Self.className,
                title,
                Self.style,
                anchor.x,
                anchor.y,
                Self.width,
                100,
                nil,
                nil,
                GetModuleHandleW(nil),
                nil,
            )
        }
        guard let handle else {
            return
        }
        Self.windows[UInt(bitPattern: handle)] = self
        WindowsHost.dialogWindows.insert(UInt(bitPattern: handle))
        view = PageView(parent: handle, placement: .afterRows)
        observe()
    }

    private func observe() {
        withObservationTracking {
            _ = makePage()
        } onChange: { [weak self] in
            onMain { self?.agentChanged() }
        }
    }

    private func agentChanged() {
        guard handle != nil else {
            return
        }
        render()
        observe()
    }

    /// Show the page, size the window to it and keep it at the edge of the work area by the icon.
    private func render() {
        guard let handle, let view else {
            return
        }
        // Read the hardware controls once per generation, as the Mac's popover does.
        if loadedGeneration != agent.controlGeneration {
            loadedGeneration = agent.controlGeneration
            for row in agent.rows where !row.display.isBuiltin {
                let display = row.display, correctionAgent = agent
                Task { await correctionAgent.loadHardwareControls(for: display) }
            }
        }
        shownRows = agent.rows
        let scaledWidth = view.scale(Self.width)
        var frame = RECT()
        GetWindowRect(handle, &frame)
        if frame.right - frame.left != scaledWidth {
            SetWindowPos(
                handle,
                nil,
                0,
                0,
                scaledWidth,
                frame.bottom - frame.top,
                UINT(SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE),
            )
        }
        let content = view.show(makePage()).height
        var outer = RECT(left: 0, top: 0, right: scaledWidth, bottom: content)
        AdjustWindowRectExForDpi(&outer, Self.style, false, Self.exStyle, view.dpi)
        let size = (width: outer.right - outer.left, height: outer.bottom - outer.top)
        let work = workArea(at: anchor)
        let margin = view.scale(12)
        var x = min(max(anchor.x - size.width / 2, work.left + margin), work.right - size.width - margin)
        var y: Int32
        if anchor.y >= work.bottom {
            y = work.bottom - size.height - margin
        } // taskbar at the bottom
        else if anchor.y <= work.top {
            y = work.top + margin
        } // at the top
        else { // at a side
            y = min(max(anchor.y - size.height / 2, work.top + margin), work.bottom - size.height - margin)
            x = anchor.x >= work.right ? work.right - size.width - margin : work.left + margin
        }
        SetWindowPos(
            handle,
            HWND(bitPattern: -1) /* HWND_TOPMOST */,
            x,
            y,
            size.width,
            size.height,
            UINT(SWP_NOACTIVATE),
        )
    }

    private func workArea(at point: POINT) -> RECT {
        var info = MONITORINFO()
        info.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        guard let monitor = MonitorFromPoint(point, DWORD(2) /* MONITOR_DEFAULTTONEAREST */ ), GetMonitorInfoW(
            monitor,
            &info,
        ) else {
            return RECT(left: 0, top: 0, right: 1_920, bottom: 1_040)
        }
        return info.rcWork
    }

    // MARK: Messages

    private func receive(_ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT? {
        switch message {
        case UINT(WM_ACTIVATE):
            if wParam & 0xFFFF == 0 /* WA_INACTIVE */ {
                close()
            }
            return 0

        case UINT(WM_CLOSE):
            close()
            return 0

        case UINT(WM_COMMAND):
            let id = Int32(wParam & 0xFFFF), event = Int32((wParam >> 16) & 0xFFFF)
            if id == Int32(IDCANCEL) {
                close()
                return 0
            }
            if id == Int32(IDOK) || id == Self.calibrate {
                close()
                onCalibrate?()
                return 0
            }
            // A row's correction switch is its base id; its sliders follow.
            guard event == Int32(BN_CLICKED), id >= 1_000, (id - 1_000).isMultiple(of: 10) else {
                return 0
            }
            let row = Int((id - 1_000) / 10)
            guard shownRows.indices.contains(row), let box = view?.control(id) else {
                return 0
            }
            let checked = SendMessageW(box, UINT(BM_GETCHECK), 0, 0) == LRESULT(BST_CHECKED)
            agent.setEnabled(checked, for: shownRows[row].id)
            return 0

        case UINT(WM_HSCROLL):
            guard let moved = view?.sliderMoved(wParam, lParam), moved.ended, moved.id >= 1_000 else {
                return 0
            }
            let row = Int((moved.id - 1_000) / 10), offset = Int((moved.id - 1_000) % 10) - 1
            guard shownRows.indices.contains(row), MonitorAdjustment.allCases.indices.contains(offset) else {
                return 0
            }
            let display = shownRows[row].display, control = MonitorAdjustment.allCases[offset], correctionAgent = agent
            let value = UInt16(clamping: moved.position)
            Task { await correctionAgent.adjust(control, to: value, for: display) }
            return 0

        case UINT(WM_CTLCOLORSTATIC):
            return view?.colour(wParam, lParam)

        case UINT(WM_DPICHANGED):
            view?.dpiChanged(to: UINT((wParam >> 16) & 0xFFFF))
            render()
            return 0

        default:
            return nil
        }
    }
}
#endif
