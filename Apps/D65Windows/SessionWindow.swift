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
    private typealias Row = PageView.Row
    private typealias Button = PageView.Button

    private enum Control: Int32 {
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

    private var view: PageView?
    /// What Esc does on the page shown now.
    private var escape: Control?
    private var closing = false

    init(flow: SessionFlow) {
        self.flow = flow
    }

    private static func cct(_ value: Double?) -> String {
        guard let value, value.isFinite, value > 1_000 else {
            return "–"
        }
        return "≈\(Int((value / 10).rounded()) * 10) K"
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

    private func button(_ control: Control, _ title: String, isDefault: Bool = false, enabled: Bool = true) -> Button {
        Button(id: control.rawValue, title: title, isDefault: isDefault, enabled: enabled)
    }

    private func makePage() -> (page: PageView.Page, escape: Control?) {
        var rows: [Row] = [.text("Step \(flow.step.rawValue + 1) of 5 · \(flow.step.title)", .secondary)]
        switch flow.step {
        case .prepare:
            rows.append(.heading("Calibrate a display"))
            let names = flow.displays.map { display in
                "\(display.name) — \(display.width) × \(display.height) · \(Int(display.refreshRate.rounded())) Hz"
                    + (display.isBuiltin ? " · built-in" : "")
            }
            rows.append(.picker(
                id: Control.display.rawValue,
                label: "Display",
                items: names,
                selected: flow.displays.firstIndex { $0.id == flow.selectedID },
            ))
            rows.append(.text("Monitor controls: \(flow.monitorSettingsText). Takes about 40 seconds.", .secondary))
            rows.append(.text(
                "Dim the room. Strong ambient light makes the blue patch unmeasurable. Leave contrast and the picture "
                    + "preset as they are: D65 records them, and changing either later makes the correction stale. "
                    + "You’ll press the iPhone face-down against the screen, inside an outline.",
                .primary,
            ))
            rows.append(.picker(
                id: Control.metric.rawValue,
                label: "Colour difference",
                items: ["CIEDE2000", "CAM16-UCS"],
                selected: flow.metric == .ciede2000 ? 0 : 1,
            ))
            rows.append(.text(flow.metricExplanation, .secondary))
            rows.append(.picker(
                id: Control.viewer.rawValue,
                label: "White target",
                items: Observer.allCases.map { "D65 for \($0.rawValue)" },
                selected: Observer.allCases.firstIndex(of: flow.viewer),
            ))
            if flow.viewer != .cie1931TwoDegree {
                rows.append(.text(flow.spectraText, .secondary))
                rows.append(.link(id: Control.importSpectra.rawValue, title: "Import Spectra…"))
                if
                    flow
                        .spectra != nil
                {
                    rows.append(.link(id: Control.removeSpectra.rawValue, title: "Remove Spectra"))
                }
            }
            if let explanation = flow.whiteTargetExplanation {
                rows.append(.text(explanation.text, explanation.isWarning ? .warning : .secondary))
            }
            rows.append(.check(
                id: Control.measureOnly.rawValue,
                title: "Measure only, without correcting",
                checked: flow.measureOnly,
                enabled: true,
            ))
            if let notice = flow.notice {
                rows.append(.text(notice, .warning))
            }
            let buttons = [
                button(.cancel, "Cancel"),
                button(.next, "Continue", isDefault: true, enabled: flow.selected != nil && flow.whiteTarget != nil),
            ]
            let hint = "Built-in displays are listed but not suggested"
            return (PageView.Page(rows: rows, buttons: buttons, hint: hint), .cancel)

        case .connect:
            rows.append(.heading("Open D65 Probe on your iPhone"))
            rows.append(.text(
                "This PC is advertising on the local network as “D65”. The iPhone connects as soon as the app is open.",
                .secondary,
            ))
            rows.append(.text("Waiting for the probe…", .primary))
            if let since = flow.waitingSince, Date().timeIntervalSince(since) > 15 {
                rows.append(.text(
                    "Still looking. Check these:\n"
                        + "• D65 Probe is open and in the foreground on the iPhone.\n"
                        + "• Both devices are on the same Wi-Fi network.\n"
                        + "• On the iPhone, Settings → Privacy & Security → Local Network allows D65 Probe.\n"
                        + "• On this PC, Windows Defender Firewall allows D65 on private networks.",
                    .primary,
                ))
            }
            if let notice = flow.notice {
                rows.append(.text(notice, .warning))
            }
            return (
                PageView
                    .Page(rows: rows, buttons: [button(.back, "Back")], hint: "Connects on its own when the app opens"),
                .back,
            )

        case .place:
            rows.append(.heading("Place the phone on the outline"))
            rows.append(.text(
                "Press the front of the iPhone flat against \(flow.selected?.name ?? "the display"), inside the "
                    + "outline, top edge up. Measuring starts when the readings settle.",
                .secondary,
            ))
            let probe = flow.probe.map { "\($0.model) · \($0.build)" } ?? "–"
            let reading = flow.placement.luminance.map { String(format: "Y %.1f", $0) } ?? "No reading yet"
            rows.append(.text("Probe: \(probe)    Reading: \(reading)", .primary))
            if let alignment = flow.placement.alignment {
                rows.append(.text(alignment.summary, .primary))
            }
            rows.append(.progress(flow.placement.steadyFraction))
            rows.append(.text(flow.placementText, .secondary))
            if let notice = flow.notice {
                rows.append(.text(notice, .warning))
            }
            let blocked = flow.placement.alignment?.blocksColourSampling == true
            let buttons = [button(.back, "Back"), button(.startNow, "Start Now", isDefault: true, enabled: !blocked)]
            let hint = blocked ? "Finish depth alignment on the iPhone" : "Return starts now · Esc goes back"
            return (PageView.Page(rows: rows, buttons: buttons, hint: hint), .back)

        case .measure:
            rows.append(.heading(flow.measureTitle))
            rows.append(.progress(Double(min(flow.patchIndex, flow.patchCount)) / Double(max(flow.patchCount, 1))))
            for pass in flow.passes {
                let white = Self.cct(pass.measured.chromaticity?.correlatedColorTemperature())
                let deltaE = String(format: "%.2f", pass.deltaE)
                rows.append(.text("Pass \(pass.number) · white \(white) · \(flow.metric.label) \(deltaE)", .primary))
            }
            if let pass = flow.verifyingPass {
                rows.append(.text("Pass \(pass) · measuring white…", .secondary))
            }
            rows.append(.text(flow.measureFootnote, .secondary))
            return (
                PageView
                    .Page(
                        rows: rows,
                        buttons: [button(.cancel, "Cancel")],
                        hint: "Esc cancels and restores the display",
                    ),
                .cancel,
            )

        case .review:
            guard let summary = flow.summary, let record = flow.record else {
                return (PageView.Page(rows: rows, buttons: [button(.done, "Done", isDefault: true)]), .done)
            }
            rows.append(.heading(summary.title))
            rows.append(.text(flow.reviewDetail ?? summary.detail, summary.tone == .critical ? .warning : .primary))
            if let saveError = flow.saveError {
                rows.append(.text("The session record couldn’t be saved: \(saveError)", .warning))
            }
            let viewer = record.viewerObserver.map { " (\($0.rawValue))" } ?? ""
            let unit = "\(record.configuration.metric.label) to D65\(viewer)"
            if record.bestGains?.isIdentity == false {
                rows.append(.text(
                    "\(unit): \(StatusText.deltaE(record.baselineDeltaE)) → \(StatusText.deltaE(record.bestDeltaE))",
                    .primary,
                ))
            } else {
                rows.append(.text("\(unit): \(StatusText.deltaE(record.baselineDeltaE))", .primary))
            }
            if let gains = record.bestGains, !gains.isIdentity {
                let change = String(
                    format: "Brightness %+.0f %% · gains R %.3f G %.3f B %.3f",
                    (gains.luminanceScale - 1) * 100,
                    gains.r,
                    gains.g,
                    gains.b,
                )
                rows.append(.text(change, .secondary))
            }
            if let suggestion = summary.suggestion {
                rows.append(.text(suggestion, .primary))
            }
            rows.append(.text(
                "Measured in this session with the phone in place. Record: \(record.id.uuidString.prefix(8))….json",
                .secondary,
            ))
            if summary.tone == .critical {
                let reset = button(.resetColours, "Reset Display Colours", isDefault: true)
                return (PageView.Page(rows: rows, buttons: [reset]), nil)
            }
            if summary.canKeep {
                rows.append(.check(
                    id: Control.compare.rawValue,
                    title: "Show the original",
                    checked: flow.comparing,
                    enabled: true,
                ))
                let choices = [button(.discard, "Discard"), button(.keep, "Keep Correction", isDefault: true)]
                let hint = "Tick “Show the original” to compare"
                return (PageView.Page(rows: rows, buttons: choices, hint: hint), .discard)
            }
            var buttons: [Button] = []
            if summary.canRetry {
                buttons.append(button(.tryAgain, "Try Again"))
            }
            buttons.append(button(.done, "Done", isDefault: true))
            return (PageView.Page(rows: rows, buttons: buttons), .done)
        }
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

    private func render() {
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

    // MARK: Messages

    private func receive(_ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT? {
        switch message {
        case UINT(WM_COMMAND):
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
            return 0

        case UINT(WM_CTLCOLORSTATIC):
            return view?.colour(wParam, lParam)

        case UINT(WM_TIMER):
            render()
            return 0

        case UINT(WM_DPICHANGED):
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

        case UINT(WM_CLOSE):
            // As on the Mac: closing cancels a run (the engine restores), drops an undecided preview
            // and gives the display back its stored correction, all through the flow's shutdown.
            close()
            return 0

        default:
            return nil
        }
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

        case .importSpectra:
            importSpectra()

        case .removeSpectra:
            flow.removeSpectra()

        case .display, .metric, .viewer, .measureOnly, .compare:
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
