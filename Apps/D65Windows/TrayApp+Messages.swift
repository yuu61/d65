#if os(Windows)
import D65Agent
import WinSDK

// MARK: Window messages

/// The window messages that drive the agent: the tray icon's clicks and menu commands, display
/// changes, power events, theme changes and the end of the Windows session.
extension TrayApp {
    enum Timer {
        static let poll: UINT_PTR = 1
        /// A short delay after a display change: drivers may still reset the ramp after announcing it.
        static let settle: UINT_PTR = 2
    }

    func receive(_ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT? {
        switch message {
        case TrayIcon.callbackMessage:
            return handleTrayIcon(lParam)

        case UINT(WM_COMMAND):
            perform(Command(rawValue: UINT(wParam & 0xFFFF)))
            return 0

        case UINT(WM_TIMER):
            return handleTimer(wParam)

        case UINT(WM_DISPLAYCHANGE):
            SetTimer(window.handle, Timer.settle, 500, nil)
            return 0

        case UINT(WM_POWERBROADCAST):
            handlePower(wParam, lParam)
            return 1

        case UINT(WM_SETTINGCHANGE):
            return handleSettingChange(lParam)

        case UINT(WM_QUERYENDSESSION):
            return 1

        case UINT(WM_ENDSESSION):
            return handleEndSession(wParam)

        case taskbarCreated where taskbarCreated != 0:
            tray?.show()
            return 0

        default:
            return nil
        }
    }

    /// A click on the tray icon: the menu on a right click, the flyout on a left click or the keyboard.
    private func handleTrayIcon(_ lParam: LPARAM) -> LRESULT {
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
    }

    private func handleTimer(_ wParam: WPARAM) -> LRESULT {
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

    /// WM_SETTINGCHANGE: redraw the icon when the theme may have changed. The message still goes on
    /// to `DefWindowProcW`.
    private func handleSettingChange(_ lParam: LPARAM) -> LRESULT? {
        if
            lParam != 0, let text = UnsafePointer<UInt16>(bitPattern: Int(lParam)),
            String(decodingCString: text, as: UTF16.self) == "ImmersiveColorSet"
        {
            refreshTray() // the taskbar may have switched between light and dark
        }
        return nil
    }

    /// WM_ENDSESSION: restore every display when the Windows session is really ending.
    private func handleEndSession(_ wParam: WPARAM) -> LRESULT {
        if wParam != 0 {
            stop("the Windows session is ending")
        }
        return 0
    }
}
#endif
