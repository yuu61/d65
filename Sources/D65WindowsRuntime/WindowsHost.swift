#if os(Windows)
import D65Agent
import D65Host
import Foundation
import WinSDK

/// What a Windows process running D65 sets up for itself: per-monitor DPI awareness, the message
/// loop that also runs the main actor, and what a console interrupt does.
public enum WindowsHost {
    /// Top-level windows whose keyboard works like a dialog's (see `runMessageLoop`). A window
    /// that registers here receives Return as `WM_COMMAND` `IDOK` and Esc as `IDCANCEL`.
    @MainActor public static var dialogWindows: Set<UInt> = []

    private static var interruptHandler: (@MainActor () -> Void)?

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
                // Tab, Return and Esc in a window with controls, as in a dialog. Only windows that
                // ask for it: the patch overlay handles Esc and Space itself.
                if
                    let root = GetAncestor(message.hwnd, UINT(GA_ROOT)),
                    MainActor.assumeIsolated({ dialogWindows.contains(UInt(bitPattern: root)) }),
                    IsDialogMessageW(root, &message)
                {
                    continue
                }
                TranslateMessage(&message)
                DispatchMessageW(&message)
            }
            _ = RunLoop.main.run(mode: .default, before: Date())
        }
    }

    /// Ctrl-C, Ctrl-Break or closing the console run `handler` on the main actor. The handler must
    /// restore the display and exit: Windows keeps a gamma ramp after the process ends.
    public static func onInterrupt(_ handler: @escaping @MainActor () -> Void) {
        interruptHandler = handler
        SetConsoleCtrlHandler({ _ in
            onMain { Self.interruptHandler?() }
            // Hold the console's close until the handler exits the process (Windows allows ~5 s).
            Sleep(5_000)
            return true
        }, true)
    }
}

@MainActor
public extension HostPlatform {
    /// Win32 patch window, GDI gamma ramps, dxva2 DDC/CI.
    static let windows = windows(journal: nil)

    /// The same, recording every ramp a session writes in `journal` (see `TableJournal`).
    static func windows(journal: TableJournal?) -> HostPlatform {
        HostPlatform(
            makeOverlay: { id in WindowsOverlay(displayID: id) },
            makeDisplay: { id in try WindowsSelectedDisplay(displayID: id, journal: journal) },
        )
    }
}

public extension CalibrationService {
    /// The Windows host: Winsock on `port`, advertised as `_d65._tcp` over DNS-SD. A GUI that also
    /// holds corrections passes its agent's `journal`, so both record the same displays.
    static func windows(
        recordDirectory: URL,
        softwareRevision: String,
        port: UInt16 = 50_515,
        journal: TableJournal? = nil,
    ) -> CalibrationService {
        CalibrationService(
            listener: WinsockListener(port: port),
            platform: .windows(journal: journal),
            recordDirectory: recordDirectory,
            softwareRevision: softwareRevision,
        )
    }
}
#endif
