#if os(Windows)
import D65Calibration
import D65Core
import D65Desktop
import D65Display
import D65WindowsRuntime
import Foundation
import Observation
import WinSDK

/// The calibration window, the counterpart of the Mac's session window: Prepare → Connect →
/// Place → Measure → Review, driven by `SessionFlow`. Every change of the flow describes the current
/// step as a page of rows, which `PageView` shows.
@MainActor
final class SessionWindow {
    enum Control: Int32 {
        case display = 100
        case metric = 101
        case viewer = 102
        case measureOnly = 103
        case importSpectra = 104
        case removeSpectra = 105
        case compare = 106
        case cancel = 120
        case next = 121
        case back = 122
        case startNow = 123
        case discard = 124
        case keep = 125
        case tryAgain = 126
        case done = 127
        case resetColours = 128
    }

    private static var windows: [UInt: SessionWindow] = [:]
    private static let className: UnsafeMutablePointer<UInt16> = {
        let name = wide("D65SessionWindow")
        let pointer = UnsafeMutablePointer<UInt16>.allocate(capacity: name.count)
        pointer.initialize(from: name, count: name.count)
        return pointer
    }()

    private static var registered = false

    /// Client size at 96 DPI.
    private static let clientSize = (width: Int32(580), height: Int32(500))
    /// WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX; WS_EX_CONTROLPARENT for Tab.
    private static let style = DWORD(0x00C0_0000 | 0x0008_0000 | 0x0002_0000), exStyle = DWORD(0x0001_0000)

    let flow: SessionFlow
    var onClosed: (() -> Void)?
    var onResetColours: (() -> Void)?
    private(set) var handle: HWND?

    private(set) var view: PageView?
    /// What Esc does on the page shown now.
    private(set) var escape: Control?

    private var closing = false

    init(flow: SessionFlow) {
        self.flow = flow
    }

    private static func frame(dpi: UINT) -> RECT {
        var frame = RECT(
            left: 0,
            top: 0,
            right: MulDiv(clientSize.width, Int32(dpi), 96),
            bottom: MulDiv(clientSize.height, Int32(dpi), 96),
        )
        AdjustWindowRectExForDpi(&frame, style, false, exStyle, dpi)
        return frame
    }

    private static func registerClass() {
        guard !registered else {
            return
        }
        registered = true
        var windowClass = WNDCLASSEXW()
        windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        windowClass.lpfnWndProc = { window, message, wParam, lParam in
            guard let window else {
                return 0
            }
            return MainActor.assumeIsolated {
                // swiftlint:disable:next prefer_self_in_static_references - a C function pointer cannot capture Self
                SessionWindow.windows[UInt(bitPattern: window)]?.receive(message, wParam, lParam)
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

    func show() {
        if handle == nil {
            create()
        }
        guard let handle else {
            return
        }
        ShowWindow(handle, Int32(SW_SHOWNORMAL))
        bringToFront()
    }

    func bringToFront() {
        guard let handle else {
            return
        }
        if IsIconic(handle) {
            ShowWindow(handle, Int32(SW_RESTORE))
        }
        SetForegroundWindow(handle)
    }

    /// Keep the window off the display being measured, when there is another one.
    func moveAway(from displayID: UInt32) {
        guard
            let handle,
            let other = WindowsDisplayDirectory.online().first(where: { $0.id != displayID })
        else {
            return
        }
        var frame = RECT()
        GetWindowRect(handle, &frame)
        let width = frame.right - frame.left, height = frame.bottom - frame.top
        let x = other.left + (other.right - other.left - width) / 2,
            y = other.top + (other.bottom - other.top - height) / 2
        SetWindowPos(handle, nil, x, y, 0, 0, UINT(SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE))
    }

    /// Window closing: the flow cancels a run (the engine restores), drops any preview and releases the probe.
    func close() {
        guard !closing else {
            return
        }
        closing = true
        let sessionFlow = flow
        Task { await sessionFlow.shutdown() }
        view?.destroy()
        view = nil
        if let handle {
            WindowsHost.dialogWindows.remove(UInt(bitPattern: handle))
            KillTimer(handle, 1)
            Self.windows[UInt(bitPattern: handle)] = nil
            DestroyWindow(handle)
        }
        handle = nil
        onClosed?()
    }

    func render() {
        guard let handle, let view else {
            return
        }
        let made = makePage()
        escape = made.escape
        // The Connect checklist appears after 15 s with nothing else changing: tick while connecting.
        if flow.step == .connect {
            SetTimer(handle, 1, 1_000, nil)
        } else {
            KillTimer(handle, 1)
        }
        view.show(made.page)
    }

    private func create() {
        Self.registerClass()
        let frame = Self.frame(dpi: GetDpiForSystem())
        handle = "Calibrate Display — D65".withWide { title in
            CreateWindowExW(
                Self.exStyle,
                Self.className,
                title,
                Self.style,
                CW_USEDEFAULT,
                CW_USEDEFAULT,
                frame.right - frame.left,
                frame.bottom - frame.top,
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
        // The window was created at the system DPI; take its monitor's if that differs.
        let dpi = GetDpiForWindow(handle)
        if dpi != GetDpiForSystem() {
            let resized = Self.frame(dpi: dpi)
            SetWindowPos(
                handle,
                nil,
                0,
                0,
                resized.right - resized.left,
                resized.bottom - resized.top,
                UINT(SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE),
            )
        }
        if let icon = TrayGlyph.icon(for: .holding, size: GetSystemMetricsForDpi(Int32(SM_CXICON), dpi), dark: false) {
            SendMessageW(handle, UINT(WM_SETICON), WPARAM(1) /* ICON_BIG */, LPARAM(Int(bitPattern: icon)))
        }
        view = PageView(parent: handle, placement: .bottom)
        render()
        observe()
    }

    private func observe() {
        withObservationTracking {
            _ = makePage()
        } onChange: { [weak self] in
            onMain { self?.flowChanged() }
        }
    }

    private func flowChanged() {
        guard handle != nil else {
            return
        }
        render()
        observe()
    }
}
#endif
