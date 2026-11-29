#if os(Windows)
import D65WindowsRuntime
import Foundation
import WinSDK

/// A hidden top-level window that receives what Windows tells every app: display changes, power
/// events, the end of the session, theme changes, and the tray icon's callbacks. A message-only
/// window would miss the broadcasts, so this one is an ordinary window that is never shown.
@MainActor
final class MessageWindow {
    private static var windows: [UInt: MessageWindow] = [:]
    /// Lives for the process: RegisterClassExW keeps the pointer.
    private static let className: UnsafeMutablePointer<UInt16> = {
        let name = wide("D65AgentMessages")
        let pointer = UnsafeMutablePointer<UInt16>.allocate(capacity: name.count)
        pointer.initialize(from: name, count: name.count)
        return pointer
    }()

    private static var registered = false

    /// Return a result to stop default handling, or nil to let `DefWindowProcW` handle it.
    var onMessage: ((UINT, WPARAM, LPARAM) -> LRESULT?)?
    private(set) var handle: HWND?

    init() {
        Self.registerClass()
        handle = "D65".withWide { title in
            // WS_OVERLAPPED, never shown; WS_EX_TOOLWINDOW keeps it out of Alt-Tab.
            CreateWindowExW(
                DWORD(0x0000_0080),
                Self.className,
                title,
                0,
                0,
                0,
                0,
                0,
                nil,
                nil,
                GetModuleHandleW(nil),
                nil,
            )
        }
        if let handle {
            Self.windows[UInt(bitPattern: handle)] = self
        }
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
                MessageWindow.windows[UInt(bitPattern: window)]?.onMessage?(message, wParam, lParam)
                    ?? DefWindowProcW(window, message, wParam, lParam)
            }
        }
        windowClass.hInstance = GetModuleHandleW(nil)
        windowClass.lpszClassName = UnsafePointer(className)
        RegisterClassExW(&windowClass)
    }
}
#endif
