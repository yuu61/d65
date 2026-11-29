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
/// Place → Measure → Review, driven by `SessionFlow`.
///
/// Every change of the flow describes the current step as a `Page` of rows. When the kinds of rows
/// stay the same, the window updates its controls in place; otherwise it builds them again. All text
/// is in STATIC controls, so Narrator reads it.
@MainActor final class SessionWindow {
    let flow: SessionFlow
    var onClosed: (() -> Void)?
    var onResetColours: (() -> Void)?
    private(set) var handle: HWND?

    private var shown: Page?
    private var controls: [Slot: HWND] = [:]
    private var tones: [UInt: Tone] = [:]
    private var dpi: UINT = 96
    private var bodyFont: HFONT?
    private var headingFont: HFONT?
    private var closing = false

    init(flow: SessionFlow) { self.flow = flow }

    // MARK: Page

    enum Tone: Equatable { case primary, secondary, warning }

    enum Control: Int32 {
        case display = 100, metric, viewer, measureOnly, importSpectra, removeSpectra, compare
        case cancel = 120, next, back, startNow, discard, keep, tryAgain, done, resetColours
    }

    enum Row: Equatable {
        case text(String, Tone)
        case heading(String)
        case picker(Control, label: String, items: [String], selected: Int?)
        case check(Control, String, checked: Bool)
        case progress(Double)
        case link(Control, String)
    }

    struct Button: Equatable {
        let control: Control
        let title: String
        var isDefault = false
        var enabled = true
    }

    struct Page: Equatable {
        var rows: [Row]
        var buttons: [Button]
        var hint: String
        /// What Esc does.
        var escape: Control?
    }

    /// Where a control sits: the row it belongs to, or a fixed place.
    enum Slot: Hashable { case row(Int), label(Int), button(Control), hint }

    private func makePage() -> Page {
        var rows: [Row] = [.text("Step \(flow.step.rawValue + 1) of 5 · \(flow.step.title)", .secondary)]
        switch flow.step {
        case .prepare:
            rows.append(.heading("Calibrate a display"))
            let names = flow.displays.map { display in
                "\(display.name) — \(display.width) × \(display.height) · \(Int(display.refreshRate.rounded())) Hz\(display.isBuiltin ? " · built-in" : "")"
            }
            rows.append(.picker(.display, label: "Display", items: names, selected: flow.displays.firstIndex { $0.id == flow.selectedID }))
            rows.append(.text("Monitor controls: \(flow.monitorSettingsText). Takes about 40 seconds.", .secondary))
            rows.append(.text("Dim the room. Strong ambient light makes the blue patch unmeasurable. Leave contrast and the picture "
                              + "preset as they are: D65 records them, and changing either later makes the correction stale. You’ll press "
                              + "the iPhone face-down against the screen, inside an outline.", .primary))
            rows.append(.picker(.metric, label: "Colour difference", items: ["CIEDE2000", "CAM16-UCS"],
                                selected: flow.metric == .ciede2000 ? 0 : 1))
            rows.append(.text(flow.metricExplanation, .secondary))
            rows.append(.picker(.viewer, label: "White target", items: Observer.allCases.map { "D65 for \($0.rawValue)" },
                                selected: Observer.allCases.firstIndex(of: flow.viewer)))
            if flow.viewer != .cie1931TwoDegree {
                rows.append(.text(flow.spectraText, .secondary))
                rows.append(.link(.importSpectra, "Import Spectra…"))
                if flow.spectra != nil { rows.append(.link(.removeSpectra, "Remove Spectra")) }
            }
            if let explanation = flow.whiteTargetExplanation {
                rows.append(.text(explanation.text, explanation.isWarning ? .warning : .secondary))
            }
            rows.append(.check(.measureOnly, "Measure only, without correcting", checked: flow.measureOnly))
            if let notice = flow.notice { rows.append(.text(notice, .warning)) }
            return Page(rows: rows, buttons: [
                Button(control: .cancel, title: "Cancel"),
                Button(control: .next, title: "Continue", isDefault: true, enabled: flow.selected != nil && flow.whiteTarget != nil),
            ], hint: "Built-in displays are listed but not suggested", escape: .cancel)
        case .connect:
            rows.append(.heading("Open D65 Probe on your iPhone"))
            rows.append(.text("This PC is advertising on the local network as “D65”. The iPhone connects as soon as the app is open.", .secondary))
            rows.append(.text("Waiting for the probe…", .primary))
            if let since = flow.waitingSince, Date().timeIntervalSince(since) > 15 {
                rows.append(.text("Still looking. Check these:\n"
                                  + "• D65 Probe is open and in the foreground on the iPhone.\n"
                                  + "• Both devices are on the same Wi-Fi network.\n"
                                  + "• On the iPhone, Settings → Privacy & Security → Local Network allows D65 Probe.\n"
                                  + "• On this PC, Windows Defender Firewall allows D65 on private networks.", .primary))
            }
            if let notice = flow.notice { rows.append(.text(notice, .warning)) }
            return Page(rows: rows, buttons: [Button(control: .back, title: "Back")],
                        hint: "Connects on its own when the app opens", escape: .back)
        case .place:
            rows.append(.heading("Place the phone on the outline"))
            rows.append(.text("Press the front of the iPhone flat against \(flow.selected?.name ?? "the display"), inside the outline, "
                              + "top edge up. Measuring starts when the readings settle.", .secondary))
            let probe = flow.probe.map { "\($0.model) · \($0.build)" } ?? "–"
            let reading = flow.placement.luminance.map { String(format: "Y %.1f", $0) } ?? "No reading yet"
            rows.append(.text("Probe: \(probe)    Reading: \(reading)", .primary))
            if let alignment = flow.placement.alignment {
                rows.append(.text(alignment.summary, .primary))
            }
            rows.append(.progress(flow.placement.steadyFraction))
            rows.append(.text(flow.placementText, .secondary))
            if let notice = flow.notice { rows.append(.text(notice, .warning)) }
            let blocked = flow.placement.alignment?.blocksColourSampling == true
            return Page(rows: rows, buttons: [
                Button(control: .back, title: "Back"),
                Button(control: .startNow, title: "Start Now", isDefault: true, enabled: !blocked),
            ], hint: blocked ? "Finish depth alignment on the iPhone" : "Return starts now · Esc goes back", escape: .back)
        case .measure:
            rows.append(.heading(flow.measureTitle))
            rows.append(.progress(Double(min(flow.patchIndex, flow.patchCount)) / Double(max(flow.patchCount, 1))))
            for pass in flow.passes {
                let white = Self.cct(pass.measured.chromaticity?.correlatedColorTemperature())
                rows.append(.text("Pass \(pass.number) · white \(white) · \(flow.metric.label) \(String(format: "%.2f", pass.deltaE))", .primary))
            }
            if let pass = flow.verifyingPass { rows.append(.text("Pass \(pass) · measuring white…", .secondary)) }
            rows.append(.text(flow.measureFootnote, .secondary))
            return Page(rows: rows, buttons: [Button(control: .cancel, title: "Cancel")],
                        hint: "Esc cancels and restores the display", escape: .cancel)
        case .review:
            guard let summary = flow.summary, let record = flow.record else {
                return Page(rows: rows, buttons: [Button(control: .done, title: "Done", isDefault: true)], hint: "", escape: .done)
            }
            rows.append(.heading(summary.title))
            rows.append(.text(flow.reviewDetail ?? summary.detail, summary.tone == .critical ? .warning : .primary))
            if let saveError = flow.saveError {
                rows.append(.text("The session record couldn’t be saved: \(saveError)", .warning))
            }
            let unit = "\(record.configuration.metric.label) to D65\(record.viewerObserver.map { " (\($0.rawValue))" } ?? "")"
            if record.bestGains?.isIdentity == false {
                rows.append(.text("\(unit): \(StatusText.deltaE(record.baselineDeltaE)) → \(StatusText.deltaE(record.bestDeltaE))", .primary))
            } else {
                rows.append(.text("\(unit): \(StatusText.deltaE(record.baselineDeltaE))", .primary))
            }
            if let gains = record.bestGains, !gains.isIdentity {
                rows.append(.text(String(format: "Brightness %+.0f %% · gains R %.3f G %.3f B %.3f",
                                         (gains.luminanceScale - 1) * 100, gains.r, gains.g, gains.b), .secondary))
            }
            if let suggestion = summary.suggestion { rows.append(.text(suggestion, .primary)) }
            rows.append(.text("Measured in this session with the phone in place. Record: \(record.id.uuidString.prefix(8))….json", .secondary))
            if summary.tone == .critical {
                return Page(rows: rows, buttons: [Button(control: .resetColours, title: "Reset Display Colours", isDefault: true)],
                            hint: "", escape: nil)
            }
            if summary.canKeep {
                rows.append(.check(.compare, "Show the original", checked: flow.comparing))
                return Page(rows: rows, buttons: [
                    Button(control: .discard, title: "Discard"),
                    Button(control: .keep, title: "Keep Correction", isDefault: true),
                ], hint: "Tick “Show the original” to compare", escape: .discard)
            }
            var buttons: [Button] = []
            if summary.canRetry { buttons.append(Button(control: .tryAgain, title: "Try Again")) }
            buttons.append(Button(control: .done, title: "Done", isDefault: true))
            return Page(rows: rows, buttons: buttons, hint: "", escape: .done)
        }
    }

    private static func permille(_ fraction: Double) -> WPARAM {
        guard fraction.isFinite else { return 0 }
        return WPARAM(max(0, min(1000, (fraction * 1000).rounded())))
    }

    private static func cct(_ value: Double?) -> String {
        guard let value, value.isFinite, value > 1000 else { return "–" }
        return "≈\(Int((value / 10).rounded()) * 10) K"
    }

    // MARK: Window

    func show() {
        if handle == nil { create() }
        guard let handle else { return }
        ShowWindow(handle, Int32(SW_SHOWNORMAL))
        bringToFront()
    }

    func bringToFront() {
        guard let handle else { return }
        if IsIconic(handle) { ShowWindow(handle, Int32(SW_RESTORE)) }
        SetForegroundWindow(handle)
    }

    /// Keep the window off the display being measured, when there is another one.
    func moveAway(from displayID: UInt32) {
        guard let handle, let other = WindowsDisplayDirectory.online().first(where: { $0.id != displayID }) else { return }
        var frame = RECT()
        GetWindowRect(handle, &frame)
        let width = frame.right - frame.left, height = frame.bottom - frame.top
        let x = other.left + (other.right - other.left - width) / 2, y = other.top + (other.bottom - other.top - height) / 2
        SetWindowPos(handle, nil, x, y, 0, 0, UINT(SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE))
    }

    /// Window closing: the flow cancels a run (the engine restores), drops any preview and releases the probe.
    func close() {
        guard !closing else { return }
        closing = true
        let flow = self.flow
        Task { await flow.shutdown() }
        if let handle {
            WindowsHost.dialogWindows.remove(UInt(bitPattern: handle))
            KillTimer(handle, 1)
            Self.windows[UInt(bitPattern: handle)] = nil
            DestroyWindow(handle)
        }
        handle = nil
        for font in [bodyFont, headingFont] { if let font { DeleteObject(font) } }
        onClosed?()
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

    private func create() {
        Self.registerClass()
        var controls = INITCOMMONCONTROLSEX(dwSize: DWORD(MemoryLayout<INITCOMMONCONTROLSEX>.size),
                                            dwICC: DWORD(ICC_STANDARD_CLASSES | ICC_PROGRESS_CLASS))
        InitCommonControlsEx(&controls)
        dpi = GetDpiForSystem()
        // WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX; WS_EX_CONTROLPARENT for Tab.
        let style = DWORD(0x00C0_0000 | 0x0008_0000 | 0x0002_0000), exStyle = DWORD(0x0001_0000)
        var frame = RECT(left: 0, top: 0, right: scale(Self.clientSize.width), bottom: scale(Self.clientSize.height))
        AdjustWindowRectExForDpi(&frame, style, false, exStyle, dpi)
        handle = "Calibrate Display — D65".withWide { title in
            CreateWindowExW(exStyle, Self.className, title, style, CW_USEDEFAULT, CW_USEDEFAULT,
                            frame.right - frame.left, frame.bottom - frame.top, nil, nil, GetModuleHandleW(nil), nil)
        }
        guard let handle else { return }
        Self.windows[UInt(bitPattern: handle)] = self
        WindowsHost.dialogWindows.insert(UInt(bitPattern: handle))
        // The window was created at the system DPI; take the monitor's if it differs.
        let actual = GetDpiForWindow(handle)
        if actual != dpi {
            dpi = actual
            var resized = RECT(left: 0, top: 0, right: scale(Self.clientSize.width), bottom: scale(Self.clientSize.height))
            AdjustWindowRectExForDpi(&resized, style, false, exStyle, dpi)
            SetWindowPos(handle, nil, 0, 0, resized.right - resized.left, resized.bottom - resized.top,
                         UINT(SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE))
        }
        if let icon = TrayGlyph.icon(for: .holding, size: Int32(GetSystemMetricsForDpi(Int32(SM_CXICON), dpi)), dark: false) {
            SendMessageW(handle, UINT(WM_SETICON), WPARAM(1) /* ICON_BIG */, LPARAM(Int(bitPattern: icon)))
        }
        makeFonts()
        render()
        observe()
    }

    private static func registerClass() {
        guard !registered else { return }
        registered = true
        var windowClass = WNDCLASSEXW()
        windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        windowClass.lpfnWndProc = { window, message, wParam, lParam in
            guard let window else { return 0 }
            return MainActor.assumeIsolated {
                SessionWindow.windows[UInt(bitPattern: window)]?.receive(message, wParam, lParam)
                    ?? DefWindowProcW(window, message, wParam, lParam)
            }
        }
        windowClass.hInstance = GetModuleHandleW(nil)
        windowClass.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32512) /* IDC_ARROW */)
        windowClass.hbrBackground = GetSysColorBrush(Int32(COLOR_WINDOW))
        windowClass.lpszClassName = UnsafePointer(className)
        RegisterClassExW(&windowClass)
    }

    private func observe() {
        withObservationTracking {
            _ = makePage()
        } onChange: { [weak self] in
            onMain { self?.flowChanged() }
        }
    }

    private func flowChanged() {
        guard handle != nil else { return }
        render()
        observe()
    }

    private func scale(_ value: Int32) -> Int32 { MulDiv(value, Int32(dpi), 96) }

    private func makeFonts() {
        for font in [bodyFont, headingFont] { if let font { DeleteObject(font) } }
        var metrics = NONCLIENTMETRICSW()
        metrics.cbSize = UINT(MemoryLayout<NONCLIENTMETRICSW>.size)
        SystemParametersInfoForDpi(UINT(SPI_GETNONCLIENTMETRICS), metrics.cbSize, &metrics, 0, dpi)
        bodyFont = CreateFontIndirectW(&metrics.lfMessageFont)
        var heading = metrics.lfMessageFont
        heading.lfHeight = Int32(Double(heading.lfHeight) * 1.5)
        heading.lfWeight = 600
        headingFont = CreateFontIndirectW(&heading)
    }

    // MARK: Messages

    private func receive(_ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT? {
        switch message {
        case UINT(WM_COMMAND):
            let id = Int32(wParam & 0xFFFF), event = Int32((wParam >> 16) & 0xFFFF)
            switch id {
            case Int32(IDOK):
                if let button = shown?.buttons.first(where: { $0.isDefault && $0.enabled }) { perform(button.control) }
            case Int32(IDCANCEL):
                if let escape = shown?.escape { perform(escape) }
            default:
                guard let control = Control(rawValue: id) else { return 0 }
                switch control {
                case .display, .metric, .viewer:
                    if event == Int32(CBN_SELCHANGE) { picked(control) }
                case .measureOnly, .compare:
                    if event == Int32(BN_CLICKED) { toggled(control) }
                default:
                    if event == Int32(BN_CLICKED) { perform(control) }
                }
            }
            return 0
        case UINT(WM_CTLCOLORSTATIC):
            guard let dc = HDC(bitPattern: Int(bitPattern: UInt(wParam))) else { return nil }
            let tone = tones[UInt(bitPattern: Int(lParam))] ?? .primary
            SetTextColor(dc, colour(tone))
            SetBkColor(dc, GetSysColor(Int32(COLOR_WINDOW)))
            return LRESULT(Int(bitPattern: GetSysColorBrush(Int32(COLOR_WINDOW))))
        case UINT(WM_TIMER):
            render()   // Connect shows its checklist after a while
            return 0
        case UINT(WM_DPICHANGED):
            dpi = UINT((wParam >> 16) & 0xFFFF)
            if let suggested = UnsafePointer<RECT>(bitPattern: Int(lParam))?.pointee, let handle {
                SetWindowPos(handle, nil, suggested.left, suggested.top, suggested.right - suggested.left,
                             suggested.bottom - suggested.top, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
            }
            makeFonts()
            shown = nil
            render()
            return 0
        case UINT(WM_CLOSE):
            // As on the Mac: closing cancels a run (the engine restores), drops an undecided preview
            // and gives the display back its stored correction, all through the flow's shutdown.
            close()
            return 0
        default:
            return nil
        }
    }

    private func colour(_ tone: Tone) -> COLORREF {
        switch tone {
        case .primary: return GetSysColor(Int32(COLOR_WINDOWTEXT))
        case .secondary: return GetSysColor(Int32(COLOR_GRAYTEXT))
        case .warning: return COLORREF(0x1C2BC4)   // RGB(196, 43, 28)
        }
    }

    private func picked(_ control: Control) {
        guard let combo = controls.first(where: { if case .row = $0.key, GetDlgCtrlID($0.value) == control.rawValue { true } else { false } })?.value
        else { return }
        let index = Int(SendMessageW(combo, UINT(CB_GETCURSEL), 0, 0))
        guard index >= 0 else { return }
        switch control {
        case .display:
            guard flow.displays.indices.contains(index) else { return }
            flow.selectedID = flow.displays[index].id
            flow.readMonitorSettings()
        case .metric:
            flow.metric = index == 0 ? .ciede2000 : .cam16ucs
            UserDefaults.standard.set(flow.metric.rawValue, forKey: "metric")
        case .viewer:
            guard Observer.allCases.indices.contains(index) else { return }
            flow.viewer = Observer.allCases[index]
            UserDefaults.standard.set(flow.viewer.rawValue, forKey: "viewer")
        default:
            break
        }
    }

    private func toggled(_ control: Control) {
        guard let box = controls.first(where: { if case .row = $0.key, GetDlgCtrlID($0.value) == control.rawValue { true } else { false } })?.value
        else { return }
        let checked = SendMessageW(box, UINT(BM_GETCHECK), 0, 0) == LRESULT(BST_CHECKED)
        switch control {
        case .measureOnly: flow.measureOnly = checked
        case .compare: flow.comparing = checked
        default: break
        }
    }

    private func perform(_ control: Control) {
        switch control {
        case .cancel:
            if flow.step == .prepare { close() } else { flow.back() }
        case .next:
            flow.showsProgressOnPatches = true
            flow.continueFromPrepare()
        case .back: flow.back()
        case .startNow: flow.startNow()
        case .tryAgain: flow.tryAgain()
        case .keep: flow.keep(); close()
        case .discard, .done: flow.discard(); close()
        case .resetColours: onResetColours?(); flow.discard(); close()
        case .importSpectra: importSpectra()
        case .removeSpectra: flow.removeSpectra()
        case .display, .metric, .viewer, .measureOnly, .compare: break
        }
    }

    private func importSpectra() {
        var path = [UInt16](repeating: 0, count: 1024)
        let filter = wide("Spectra (*.csv;*.tsv;*.txt)\0*.csv;*.tsv;*.txt\0All files (*.*)\0*.*\0")
        let title = wide("Choose a CSV of wavelength, red, green, blue measured on full-drive primary patches")
        let chosen = filter.withUnsafeBufferPointer { filter in
            title.withUnsafeBufferPointer { title in
                path.withUnsafeMutableBufferPointer { path -> Bool in
                    var dialog = OPENFILENAMEW()
                    dialog.lStructSize = DWORD(MemoryLayout<OPENFILENAMEW>.size)
                    dialog.hwndOwner = handle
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
        guard chosen else { return }
        let file = String(decoding: path.prefix { $0 != 0 }, as: UTF16.self)
        flow.importSpectra(from: URL(fileURLWithPath: file))
    }

    // MARK: Controls

    private func render() {
        guard let handle else { return }
        let page = makePage()
        // The Connect checklist appears after 15 s with nothing else changing: tick while connecting.
        if flow.step == .connect { SetTimer(handle, 1, 1000, nil) } else { KillTimer(handle, 1) }
        guard page != shown else { return }
        let rebuild = shown.map { !Self.sameShape($0, page) } ?? true
        let focusDefault = rebuild
        if rebuild { build(page) } else { update(page) }
        shown = page
        layout(page)
        if focusDefault, let control = page.buttons.first(where: { $0.isDefault && $0.enabled })?.control,
           let button = controls[.button(control)] {
            SetFocus(button)
        }
    }

    private static func sameShape(_ a: Page, _ b: Page) -> Bool {
        guard a.rows.count == b.rows.count, a.buttons.map(\.control) == b.buttons.map(\.control) else { return false }
        return zip(a.rows, b.rows).allSatisfy { kind($0) == kind($1) }
    }

    private static func kind(_ row: Row) -> String {
        switch row {
        case .text: "text"
        case .heading: "heading"
        case .picker(let control, _, _, _): "picker \(control.rawValue)"
        case .check(let control, _, _): "check \(control.rawValue)"
        case .progress: "progress"
        case .link(let control, _): "link \(control.rawValue)"
        }
    }

    private func build(_ page: Page) {
        for control in controls.values { DestroyWindow(control) }
        controls = [:]
        tones = [:]
        for (index, row) in page.rows.enumerated() {
            switch row {
            case .text(let text, let tone):
                controls[.row(index)] = child("STATIC", text, style: 0x80 /* SS_NOPREFIX */, tone: tone)
            case .heading(let text):
                controls[.row(index)] = child("STATIC", text, style: 0x80, font: headingFont)
            case .picker(let control, let label, let items, let selected):
                controls[.label(index)] = child("STATIC", label, style: 0x80, tone: .secondary)
                // CBS_DROPDOWNLIST | WS_VSCROLL | WS_TABSTOP; the height is the dropped list's.
                let combo = child("COMBOBOX", nil, style: 0x0003 | 0x0020_0000 | 0x0001_0000, id: control, height: 240)
                fill(combo, items, selected: selected)
                controls[.row(index)] = combo
            case .check(let control, let title, let checked):
                // BS_AUTOCHECKBOX | WS_TABSTOP
                let box = child("BUTTON", title, style: 0x0003 | 0x0001_0000, id: control)
                SendMessageW(box, UINT(BM_SETCHECK), WPARAM(checked ? 1 : 0), 0)
                controls[.row(index)] = box
            case .progress(let fraction):
                let bar = child(PROGRESS_CLASSW, nil, style: 0)
                SendMessageW(bar, UINT(PBM_SETRANGE32), 0, 1000)
                SendMessageW(bar, UINT(PBM_SETPOS), Self.permille(fraction), 0)
                controls[.row(index)] = bar
            case .link(let control, let title):
                controls[.row(index)] = child("BUTTON", title, style: 0x0001_0000, id: control)
            }
        }
        for button in page.buttons {
            // BS_DEFPUSHBUTTON or BS_PUSHBUTTON, WS_TABSTOP
            let style: DWORD = (button.isDefault ? 0x0001 : 0x0000) | 0x0001_0000
            let made = child("BUTTON", button.title, style: style, id: button.control)
            EnableWindow(made, button.enabled)
            controls[.button(button.control)] = made
        }
        controls[.hint] = child("STATIC", page.hint, style: 0x80, tone: .secondary)
    }

    private func update(_ page: Page) {
        for (index, row) in page.rows.enumerated() {
            guard let control = controls[.row(index)] else { continue }
            switch row {
            case .text(let text, let tone):
                setText(control, text)
                tones[UInt(bitPattern: control)] = tone
                InvalidateRect(control, nil, true)
            case .heading(let text):
                setText(control, text)
            case .picker(_, let label, let items, let selected):
                if let labelControl = controls[.label(index)] { setText(labelControl, label) }
                if case .picker(_, _, let oldItems, _)? = shown?.rows[index], oldItems == items {
                    SendMessageW(control, UINT(CB_SETCURSEL), WPARAM(bitPattern: Int64(selected ?? -1)), 0)
                } else {
                    fill(control, items, selected: selected)
                }
            case .check(_, let title, let checked):
                setText(control, title)
                SendMessageW(control, UINT(BM_SETCHECK), WPARAM(checked ? 1 : 0), 0)
            case .progress(let fraction):
                SendMessageW(control, UINT(PBM_SETPOS), Self.permille(fraction), 0)
            case .link(_, let title):
                setText(control, title)
            }
        }
        for button in page.buttons {
            guard let control = controls[.button(button.control)] else { continue }
            setText(control, button.title)
            EnableWindow(control, button.enabled)
        }
        if let hint = controls[.hint] { setText(hint, page.hint) }
    }

    /// Stack the rows top-down, the buttons along the bottom right and the hint at the bottom left.
    private func layout(_ page: Page) {
        guard let handle else { return }
        var client = RECT()
        GetClientRect(handle, &client)
        let margin = scale(22), gap = scale(9), width = client.right - 2 * margin
        let labelWidth = scale(140)
        var y = margin
        for (index, row) in page.rows.enumerated() {
            guard let control = controls[.row(index)] else { continue }
            switch row {
            case .text(let text, _):
                let height = textHeight(text, font: bodyFont, width: width)
                move(control, margin, y, width, height)
                y += height + gap
            case .heading(let text):
                let height = textHeight(text, font: headingFont, width: width)
                move(control, margin, y, width, height)
                y += height + gap
            case .picker:
                var field = RECT()
                GetWindowRect(control, &field)
                let fieldHeight = max(scale(22), field.bottom - field.top)
                if let label = controls[.label(index)] {
                    let labelHeight = textHeight("Ag", font: bodyFont, width: labelWidth)
                    move(label, margin, y + (fieldHeight - labelHeight) / 2, labelWidth, labelHeight)
                }
                SetWindowPos(control, nil, margin + labelWidth, y, width - labelWidth, scale(240), UINT(SWP_NOZORDER | SWP_NOACTIVATE))
                y += fieldHeight + gap
            case .check:
                let height = scale(22)
                move(control, margin, y, width, height)
                y += height + gap
            case .progress:
                let height = scale(8)
                move(control, margin, y, width, height)
                y += height + gap
            case .link(_, let title):
                let height = scale(26)
                move(control, margin, y, textWidth(title) + scale(24), height)
                y += height + gap / 2
            }
        }
        // Buttons, right to left from the corner.
        let buttonHeight = scale(28), bottom = client.bottom - margin
        var right = client.right - margin
        for button in page.buttons.reversed() {
            guard let control = controls[.button(button.control)] else { continue }
            let buttonWidth = max(scale(92), textWidth(button.title) + scale(28))
            move(control, right - buttonWidth, bottom - buttonHeight, buttonWidth, buttonHeight)
            right -= buttonWidth + scale(8)
        }
        if let hint = controls[.hint] {
            let height = textHeight("Ag", font: bodyFont, width: width)
            move(hint, margin, bottom - buttonHeight + (buttonHeight - height) / 2, max(0, right - margin - scale(8)), height)
        }
    }

    private func child(_ className: String, _ text: String?, style: DWORD, id: Control? = nil,
                       tone: Tone = .primary, font: HFONT? = nil, height: Int32 = 20) -> HWND? {
        className.withWide { child(UnsafePointer($0), text, style: style, id: id, tone: tone, font: font, height: height) }
    }

    private func child(_ className: UnsafePointer<UInt16>, _ text: String?, style: DWORD, id: Control? = nil,
                       tone: Tone = .primary, font: HFONT? = nil, height: Int32 = 20) -> HWND? {
        // WS_CHILD | WS_VISIBLE
        let made = (text ?? "").withWide { title in
            CreateWindowExW(0, className, title, DWORD(0x4000_0000 | 0x1000_0000) | style, 0, 0, scale(100), scale(height),
                            handle, HMENU(bitPattern: Int(id?.rawValue ?? 0)), GetModuleHandleW(nil), nil)
        }
        guard let made else { return nil }
        SendMessageW(made, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: font ?? bodyFont)), 1)
        tones[UInt(bitPattern: made)] = tone
        return made
    }

    private func fill(_ combo: HWND?, _ items: [String], selected: Int?) {
        guard let combo else { return }
        SendMessageW(combo, UINT(CB_RESETCONTENT), 0, 0)
        for item in items {
            _ = item.withWide { SendMessageW(combo, UINT(CB_ADDSTRING), 0, LPARAM(Int(bitPattern: $0))) }
        }
        SendMessageW(combo, UINT(CB_SETCURSEL), WPARAM(bitPattern: Int64(selected ?? -1)), 0)
    }

    private func setText(_ control: HWND, _ text: String) {
        var length = Int(GetWindowTextLengthW(control)) + 1
        var current = [UInt16](repeating: 0, count: length)
        length = Int(GetWindowTextW(control, &current, Int32(length)))
        guard String(decoding: current.prefix(length), as: UTF16.self) != text else { return }
        _ = text.withWide { SetWindowTextW(control, $0) }
    }

    private func move(_ control: HWND, _ x: Int32, _ y: Int32, _ width: Int32, _ height: Int32) {
        SetWindowPos(control, nil, x, y, width, height, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
    }

    private func textHeight(_ text: String, font: HFONT?, width: Int32) -> Int32 {
        measure(text, font: font, width: width).bottom
    }

    private func textWidth(_ text: String) -> Int32 {
        measure(text, font: bodyFont, width: 0, singleLine: true).right
    }

    private func measure(_ text: String, font: HFONT?, width: Int32, singleLine: Bool = false) -> RECT {
        var rect = RECT(left: 0, top: 0, right: width, bottom: 0)
        guard let handle, let dc = GetDC(handle) else { return rect }
        defer { ReleaseDC(handle, dc) }
        let old = SelectObject(dc, font)
        defer { SelectObject(dc, old) }
        var characters = wide(text.isEmpty ? " " : text)
        // DT_CALCRECT | DT_NOPREFIX, wrapping unless one line is asked for.
        let format = UINT(0x400 | 0x800) | (singleLine ? UINT(0x20) : UINT(0x10))
        DrawTextW(dc, &characters, -1, &rect, format)
        return rect
    }
}
#endif
