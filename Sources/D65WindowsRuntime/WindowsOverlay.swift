#if os(Windows)
import D65Calibration
import D65Host
import Foundation
import WinSDK

/// Full-screen patches on the target display: a topmost borderless window that takes focus so Esc
/// always ends a session, hides the cursor, keeps its guidance at the edges away from the sensor, and
/// holds the display awake while it is up.
@MainActor
public final class WindowsOverlay: HostOverlay {
    // MARK: Window

    private static var overlays: [UInt: WindowsOverlay] = [:]
    /// Lives for the process: RegisterClassExW keeps the pointer.
    private static let className: UnsafeMutablePointer<UInt16> = {
        let name = wide("D65PatchOverlay")
        let pointer = UnsafeMutablePointer<UInt16>.allocate(capacity: name.count)
        pointer.initialize(from: name, count: name.count)
        return pointer
    }()

    private static var registered = false

    public let displayID: UInt32
    public var showsProgress = true
    public var onCancel: (() -> Void)?
    public var onStartNow: (() -> Void)?

    private let display: WindowsDisplay
    private var window: HWND?

    /// What the next paint draws.
    private var frame = OverlayFrame()

    public init?(displayID: UInt32) {
        guard let found = WindowsDisplayDirectory.display(id: displayID) else {
            return nil
        }
        display = found
        self.displayID = displayID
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
                WindowsOverlay.overlays[UInt(bitPattern: window)]?.handle(window, message, wParam, lParam)
                    ?? DefWindowProcW(window, message, wParam, lParam)
            }
        }
        windowClass.hInstance = GetModuleHandleW(nil)
        windowClass.lpszClassName = UnsafePointer(className)
        RegisterClassExW(&windowClass)
    }

    public func show(_ patch: CalibrationPatch) {
        open()
        frame.outline = nil
        frame.hint = nil
        frame.fill = OverlayFrame.Colour(r: patch.red, g: patch.green, b: patch.blue)
        frame.luminance = 0.2126 * patch.red + 0.7152 * patch.green + 0.0722 * patch.blue
        repaint()
    }

    public func showPlacement(probeModel: String?, hint: String) {
        open()
        frame.fill = OverlayFrame.Colour(r: 1, g: 1, b: 1)
        frame.luminance = 1
        let phone = PhoneOutline.millimetres(model: probeModel)
        let perMM = pixelsPerMillimetre()
        frame.outline = (Int32(phone.width * perMM), Int32(phone.height * perMM))
        frame.hint = hint
        frame.footer = "Space to start now · Esc to cancel"
        frame.fraction = nil
        repaint()
    }

    public func setHint(_ hint: String) {
        frame.hint = hint
        repaint()
    }

    public func setProgress(_ text: String, fraction: Double?) {
        guard showsProgress else {
            return
        }
        frame.footer = text + " · Esc to cancel"
        frame.fraction = fraction
        repaint()
    }

    public func close() {
        guard let window else {
            return
        }
        Self.overlays[UInt(bitPattern: window)] = nil
        DestroyWindow(window)
        self.window = nil
        // ES_CONTINUOUS alone clears the display-required state set in open().
        SetThreadExecutionState(EXECUTION_STATE(0x8000_0000))
    }

    private func open() {
        guard window == nil else {
            return
        }
        Self.registerClass()
        let width = display.right - display.left, height = display.bottom - display.top
        let created = "D65".withWide { title in
            CreateWindowExW(
                DWORD(0x0000_0008 | 0x0000_0080), // WS_EX_TOPMOST | WS_EX_TOOLWINDOW
                Self.className,
                title,
                DWORD(0x8000_0000 | 0x1000_0000), // WS_POPUP | WS_VISIBLE
                display.left,
                display.top,
                width,
                height,
                nil,
                nil,
                GetModuleHandleW(nil),
                nil,
            )
        }
        guard let created else {
            return
        }
        window = created
        Self.overlays[UInt(bitPattern: created)] = self
        SetForegroundWindow(created)
        SetFocus(created)
        // ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED: no idle sleep or screen saver
        // may blank the patch the phone is reading.
        SetThreadExecutionState(EXECUTION_STATE(0x8000_0000 | 0x2 | 0x1))
    }

    private func repaint() {
        guard let window else {
            return
        }
        InvalidateRect(window, nil, false)
        UpdateWindow(window)
    }

    private func handle(_ window: HWND, _ message: UINT, _ wParam: WPARAM, _: LPARAM) -> LRESULT? {
        switch message {
        case UINT(WM_PAINT):
            var paint = PAINTSTRUCT()
            if let deviceContext = BeginPaint(window, &paint) {
                frame.draw(deviceContext, window: window)
            }
            EndPaint(window, &paint)
            return 0

        case UINT(WM_ERASEBKGND):
            return 1

        case UINT(WM_SETCURSOR):
            SetCursor(nil)
            return 1

        case UINT(WM_KEYDOWN):
            switch Int32(truncatingIfNeeded: wParam) {
            case VK_ESCAPE:
                onCancel?()
                return 0

            case VK_SPACE:
                onStartNow?()
                return 0

            default:
                return nil
            }

        default:
            return nil
        }
    }

    /// Physical pixels per millimetre from the monitor's EDID-derived raw DPI; ~110 ppi when unknown.
    private func pixelsPerMillimetre() -> Double {
        typealias GetDpi = @convention(c) (HMONITOR?, Int32, UnsafeMutablePointer<UINT>?, UnsafeMutablePointer<UINT>?)
            -> HRESULT
        var x: UINT = 0, y: UINT = 0
        if
            let getDpi = systemFunction("Shcore.dll", "GetDpiForMonitor", as: GetDpi.self),
            let monitor = WindowsDisplayDirectory.monitorHandle(deviceName: display.deviceName),
            getDpi(monitor, 2 /* MDT_RAW_DPI */, &x, &y) == 0, x > 0
        {
            return Double(x) / 25.4
        }
        return 110 / 25.4
    }
}
#endif
