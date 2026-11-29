#if os(Windows)
import D65Core
import D65Desktop
import D65WindowsRuntime
import Foundation
import WinSDK

// MARK: Messages

/// The session window's messages: the page's controls, Return and Esc, the Connect timer, DPI
/// changes and closing.
extension SessionWindow {
    func receive(_ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT? {
        switch message {
        case UINT(WM_COMMAND):
            return handleCommand(wParam)

        case UINT(WM_CTLCOLORSTATIC):
            return view?.colour(wParam, lParam)

        case UINT(WM_TIMER):
            render()
            return 0

        case UINT(WM_DPICHANGED):
            return handleDPIChange(wParam, lParam)

        case UINT(WM_CLOSE):
            // As on the Mac: closing cancels a run (the engine restores), drops an undecided preview
            // and gives the display back its stored correction, all through the flow's shutdown.
            close()
            return 0

        default:
            return nil
        }
    }

    /// WM_COMMAND: Return presses the page's default button, Esc does what the page says, and a
    /// control reports a choice, a tick or a click.
    private func handleCommand(_ wParam: WPARAM) -> LRESULT {
        let id = Int32(wParam & 0xFFFF), event = Int32((wParam >> 16) & 0xFFFF)
        switch id {
        case Int32(IDOK):
            if
                let defaultID = view?.page?.buttons.first(where: { $0.isDefault && $0.enabled })?.id,
                let control = Control(rawValue: defaultID)
            {
                perform(control)
            }

        case Int32(IDCANCEL):
            if let escape {
                perform(escape)
            }

        default:
            guard let control = Control(rawValue: id) else {
                return 0
            }
            handle(event, from: control)
        }
        return 0
    }

    /// A notification from one of the page's controls: a picker's new choice, a box ticked or a
    /// button clicked.
    private func handle(_ event: Int32, from control: Control) {
        switch control {
        case .display, .metric, .viewer:
            if event == Int32(CBN_SELCHANGE) {
                picked(control)
            }

        case .measureOnly, .compare:
            if event == Int32(BN_CLICKED) {
                toggled(control)
            }

        default:
            if event == Int32(BN_CLICKED) {
                perform(control)
            }
        }
    }

    /// WM_DPICHANGED: take the frame Windows suggests for the new DPI, then lay the page out again.
    private func handleDPIChange(_ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
        if let suggested = UnsafePointer<RECT>(bitPattern: Int(lParam))?.pointee, let handle {
            SetWindowPos(
                handle,
                nil,
                suggested.left,
                suggested.top,
                suggested.right - suggested.left,
                suggested.bottom - suggested.top,
                UINT(SWP_NOZORDER | SWP_NOACTIVATE),
            )
        }
        view?.dpiChanged(to: UINT((wParam >> 16) & 0xFFFF))
        return 0
    }

    private func picked(_ control: Control) {
        guard let combo = view?.control(control.rawValue) else {
            return
        }
        let index = Int(SendMessageW(combo, UINT(CB_GETCURSEL), 0, 0))
        guard index >= 0 else {
            return
        }
        switch control {
        case .display:
            guard flow.displays.indices.contains(index) else {
                return
            }
            flow.selectedID = flow.displays[index].id
            flow.readMonitorSettings()

        case .metric:
            flow.metric = index == 0 ? .ciede2000 : .cam16ucs
            UserDefaults.standard.set(flow.metric.rawValue, forKey: "metric")

        case .viewer:
            guard Observer.allCases.indices.contains(index) else {
                return
            }
            flow.viewer = Observer.allCases[index]
            UserDefaults.standard.set(flow.viewer.rawValue, forKey: "viewer")

        default:
            break
        }
    }

    private func toggled(_ control: Control) {
        guard let box = view?.control(control.rawValue) else {
            return
        }
        let checked = SendMessageW(box, UINT(BM_GETCHECK), 0, 0) == LRESULT(BST_CHECKED)
        switch control {
        case .measureOnly:
            flow.measureOnly = checked

        case .compare:
            flow.comparing = checked

        default:
            break
        }
    }

    private func perform(_ control: Control) {
        switch control {
        case .cancel, .next, .back, .startNow, .tryAgain:
            navigate(control)

        case .keep, .discard, .done, .resetColours:
            finish(control)

        case .importSpectra:
            importSpectra()

        case .removeSpectra:
            flow.removeSpectra()

        case .display, .metric, .viewer, .measureOnly, .compare:
            break
        }
    }

    /// The buttons that move between the steps.
    private func navigate(_ control: Control) {
        switch control {
        case .cancel:
            if flow.step == .prepare {
                close()
            } else {
                flow.back()
            }

        case .next:
            flow.showsProgressOnPatches = true
            flow.continueFromPrepare()

        case .back:
            flow.back()

        case .startNow:
            flow.startNow()

        case .tryAgain:
            flow.tryAgain()

        default:
            break
        }
    }

    /// The buttons that end the session and close the window.
    private func finish(_ control: Control) {
        switch control {
        case .keep:
            flow.keep()
            close()

        case .discard, .done:
            flow.discard()
            close()

        case .resetColours:
            onResetColours?()
            flow.discard()
            close()

        default:
            break
        }
    }

    private func importSpectra() {
        var path = [UInt16](repeating: 0, count: 1_024)
        let filter = wide("Spectra (*.csv;*.tsv;*.txt)\0*.csv;*.tsv;*.txt\0All files (*.*)\0*.*\0")
        let title = wide("Choose a CSV of wavelength, red, green, blue measured on full-drive primary patches")
        let owner = handle
        let chosen = filter.withUnsafeBufferPointer { filter in
            title.withUnsafeBufferPointer { title in
                path.withUnsafeMutableBufferPointer { path -> Bool in
                    var dialog = OPENFILENAMEW()
                    dialog.lStructSize = DWORD(MemoryLayout<OPENFILENAMEW>.size)
                    dialog.hwndOwner = owner
                    dialog.lpstrFilter = filter.baseAddress
                    dialog.lpstrFile = path.baseAddress
                    dialog.nMaxFile = DWORD(path.count)
                    dialog.lpstrTitle = title.baseAddress
                    // OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR
                    dialog.Flags = DWORD(0x1000 | 0x800 | 0x8)
                    return GetOpenFileNameW(&dialog)
                }
            }
        }
        guard chosen else {
            return
        }
        let file = String(decoding: path.prefix { $0 != 0 }, as: UTF16.self)
        flow.importSpectra(from: URL(fileURLWithPath: file))
    }
}
#endif
