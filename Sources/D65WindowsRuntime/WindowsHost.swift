#if os(Windows)
import D65Agent
import D65Host
import Foundation
import WinSDK

extension HostPlatform {
    /// Win32 patch window, GDI gamma ramps, dxva2 DDC/CI.
    @MainActor public static let windows = windows(journal: nil)

    /// The same, recording every ramp a session writes in `journal` (see `TableJournal`).
    @MainActor public static func windows(journal: TableJournal?) -> HostPlatform {
        HostPlatform(
            makeOverlay: { id in WindowsOverlay(displayID: id) },
            makeDisplay: { id in try WindowsSelectedDisplay(displayID: id, journal: journal) })
    }
}

extension CalibrationService {
    /// The Windows host: Winsock on `port`, advertised as `_d65._tcp` over DNS-SD. A GUI that also
    /// holds corrections passes its agent's `journal`, so both record the same displays.
    public static func windows(port: UInt16 = 50515, recordDirectory: URL, softwareRevision: String,
                               journal: TableJournal? = nil) -> CalibrationService {
        CalibrationService(listener: WinsockListener(port: port), platform: .windows(journal: journal),
                           recordDirectory: recordDirectory, softwareRevision: softwareRevision)
    }
}

public enum WindowsHost {
    /// Call before creating any window: coordinates and the outline's physical size are in real pixels
    /// only when the process is per-monitor DPI aware.
    public static func prepare() {
        // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 is (DPI_AWARENESS_CONTEXT)-4.
        _ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT(bitPattern: -4))
    }

    /// Pumps Win32 messages for the patch window and runs the main queue (and so the main actor)
    /// in between, until the process exits.
    ///
    /// Work queued for the main actor from another thread waits for the next wake, at most
    /// `waitMilliseconds` (read before every wait): 10 ms suits a session, while an idle tray app
    /// can wait longer. Window messages wake the loop at once.
    public static func runMessageLoop(waitMilliseconds: @escaping @MainActor () -> DWORD = { 10 }) -> Never {
        var message = MSG()
        while true {
            let wait = MainActor.assumeIsolated { waitMilliseconds() }
            // QS_ALLINPUT, or the timeout, whichever comes first.
            MsgWaitForMultipleObjects(0, nil, false, wait, DWORD(0x04FF))
            while PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {
                TranslateMessage(&message)
                DispatchMessageW(&message)
            }
            RunLoop.main.run(mode: .default, before: Date())
        }
    }

    private static var interruptHandler: (@MainActor () -> Void)?

    /// Ctrl-C, Ctrl-Break or closing the console run `handler` on the main actor. The handler must
    /// restore the display and exit: Windows keeps a gamma ramp after the process ends.
    public static func onInterrupt(_ handler: @escaping @MainActor () -> Void) {
        interruptHandler = handler
        SetConsoleCtrlHandler({ _ in
            onMain { WindowsHost.interruptHandler?() }
            // Hold the console's close until the handler exits the process (Windows allows ~5 s).
            Sleep(5000)
            return true
        }, true)
    }
}
#endif
