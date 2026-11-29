#if os(Windows)
import D65WindowsRuntime
import Foundation
import WinSDK

/// Rows of Win32 controls in a parent window, described as a `Page` and shown again whenever the
/// state behind them changes. While the page keeps its shape (the same kinds of rows and the same
/// buttons) the controls are updated in place, so focus and a dragged slider survive; otherwise they
/// are built again. All text is in STATIC controls, so Narrator reads it.
@MainActor
final class PageView {
    enum Tone: Equatable { case primary, secondary, warning, strong }

    /// A slider row: a labelled track from 0 to `maximum` with its thumb at `position`.
    struct Slider: Equatable {
        let id: Int32
        let label: String
        let maximum: Int
        let position: Int
        let enabled: Bool
    }

    enum Row: Equatable {
        case text(String, Tone)
        case heading(String)
        case picker(id: Int32, label: String, items: [String], selected: Int?)
        case check(id: Int32, title: String, checked: Bool, enabled: Bool)
        case progress(Double)
        case link(id: Int32, title: String)
        case slider(Slider)
    }

    /// What a slider reports as it moves.
    struct SliderMove {
        let id: Int32
        let position: Int
        /// The mouse was released or a key step was made, which is when a value should be applied.
        let ended: Bool
    }

    struct Button: Equatable {
        let id: Int32
        let title: String
        var isDefault = false
        var enabled = true
    }

    struct Page: Equatable {
        var rows: [Row]
        var buttons: [Button]
        var hint = ""
    }

    /// Buttons along the bottom edge of the parent (a window), or right after the rows (a flyout).
    enum ButtonPlacement { case bottom, afterRows }

    private enum Slot: Hashable { case row(Int), label(Int), value(Int), button(Int32), hint }

    private(set) var page: Page?
    private(set) var dpi: UINT

    private let parent: HWND
    private let placement: ButtonPlacement
    private var controls: [Slot: HWND] = [:]
    private var tones: [UInt: Tone] = [:]
    private var bodyFont: HFONT?
    private var strongFont: HFONT?
    private var headingFont: HFONT?

    init(parent: HWND, placement: ButtonPlacement) {
        self.parent = parent
        self.placement = placement
        dpi = GetDpiForWindow(parent)
        var common = INITCOMMONCONTROLSEX(
            dwSize: DWORD(MemoryLayout<INITCOMMONCONTROLSEX>.size),
            dwICC: DWORD(ICC_STANDARD_CLASSES | ICC_PROGRESS_CLASS | ICC_BAR_CLASSES),
        )
        InitCommonControlsEx(&common)
        makeFonts()
    }

    // MARK: Building

    private static func id(of row: Row) -> Int32? {
        switch row {
        case let .picker(id, _, _, _), let .check(id, _, _, _), let .link(id, _):
            id

        case let .slider(slider):
            slider.id

        case .text, .heading, .progress:
            nil
        }
    }

    private static func sameShape(_ a: Page, _ b: Page) -> Bool {
        guard a.rows.count == b.rows.count, a.buttons.map(\.id) == b.buttons.map(\.id) else {
            return false
        }
        return zip(a.rows, b.rows).allSatisfy { kind($0) == kind($1) }
    }

    private static func kind(_ row: Row) -> String {
        switch row {
        case let .text(_, tone):
            tone == .strong ? "strong" : "text"

        case .heading:
            "heading"

        case let .picker(id, _, _, _):
            "picker \(id)"

        case let .check(id, _, _, _):
            "check \(id)"

        case .progress:
            "progress"

        case let .link(id, _):
            "link \(id)"

        case let .slider(slider):
            "slider \(slider.id) \(slider.maximum)"
        }
    }

    private static func colour(_ tone: Tone) -> COLORREF {
        switch tone {
        case .primary, .strong:
            GetSysColor(Int32(COLOR_WINDOWTEXT))

        case .secondary:
            GetSysColor(Int32(COLOR_GRAYTEXT))

        case .warning:
            COLORREF(0x1C2BC4) // RGB(196, 43, 28)
        }
    }

    private static func permille(_ fraction: Double) -> WPARAM {
        guard fraction.isFinite else {
            return 0
        }
        return WPARAM(max(0, min(1_000, (fraction * 1_000).rounded())))
    }

    func scale(_ value: Int32) -> Int32 {
        MulDiv(value, Int32(dpi), 96)
    }

    /// Show `page`. Returns whether the controls were built again (the owner may move focus) and
    /// the height the rows and buttons take, for a parent that sizes itself to its content.
    @discardableResult
    func show(_ page: Page) -> (rebuilt: Bool, height: Int32) {
        let rebuild = self.page.map { !Self.sameShape($0, page) } ?? true
        if rebuild {
            build(page)
        } else if page != self.page {
            update(page)
        }
        self.page = page
        let height = layout(page)
        if
            rebuild, let id = page.buttons.first(where: { $0.isDefault && $0.enabled })?.id,
            let button = controls[.button(id)]
        {
            SetFocus(button)
        }
        return (rebuild, height)
    }

    func dpiChanged(to dpi: UINT) {
        self.dpi = dpi
        makeFonts()
        if let page {
            self.page = nil
            show(page)
        }
    }

    func destroy() {
        for control in controls.values {
            DestroyWindow(control)
        }
        controls = [:]
        for font in [bodyFont, strongFont, headingFont] {
            if let font {
                DeleteObject(font)
            }
        }
    }

    /// The control showing the row or button with `id`.
    func control(_ id: Int32) -> HWND? {
        if let button = controls[.button(id)] {
            return button
        }
        guard let index = page?.rows.firstIndex(where: { Self.id(of: $0) == id }) else {
            return nil
        }
        return controls[.row(index)]
    }

    /// The row id of a control, for WM_COMMAND and WM_HSCROLL.
    func id(of control: HWND) -> Int32? {
        guard let slot = controls.first(where: { $0.value == control })?.key else {
            return nil
        }
        switch slot {
        case let .row(index):
            return page.flatMap { Self.id(of: $0.rows[index]) }

        case let .button(id):
            return id

        default:
            return nil
        }
    }

    /// WM_CTLCOLORSTATIC: each text in its tone, on the window colour.
    func colour(_ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT? {
        guard let deviceContext = HDC(bitPattern: Int(bitPattern: UInt(wParam))) else {
            return nil
        }
        let tone = tones[UInt(bitPattern: Int(lParam))] ?? .primary
        SetTextColor(deviceContext, Self.colour(tone))
        SetBkColor(deviceContext, GetSysColor(Int32(COLOR_WINDOW)))
        return LRESULT(Int(bitPattern: GetSysColorBrush(Int32(COLOR_WINDOW))))
    }

    /// A slider moved: show its value as it goes. Returns the slider's id and position, and whether
    /// the move has ended (mouse released or a key step), which is when a value should be applied.
    func sliderMoved(_ wParam: WPARAM, _ lParam: LPARAM) -> SliderMove? {
        guard
            let slider = HWND(bitPattern: Int(lParam)), let id = id(of: slider),
            let index = page?.rows.firstIndex(where: { Self.id(of: $0) == id })
        else {
            return nil
        }
        let position = Int(SendMessageW(slider, UINT(TBM_GETPOS), 0, 0))
        if let value = controls[.value(index)] {
            setText(value, "\(position)")
        }
        let code = Int32(wParam & 0xFFFF)
        return SliderMove(id: id, position: position, ended: code == Int32(TB_ENDTRACK))
    }

    func textWidth(_ text: String) -> Int32 {
        measure(text, font: bodyFont, width: 0, singleLine: true).right
    }

    private func build(_ page: Page) {
        for control in controls.values {
            DestroyWindow(control)
        }
        controls = [:]
        tones = [:]
        for (index, row) in page.rows.enumerated() {
            switch row {
            case let .text(text, tone):
                controls[.row(index)] = child(
                    "STATIC",
                    text,
                    style: 0x80 /* SS_NOPREFIX */,
                    tone: tone,
                    font: tone == .strong ? strongFont : bodyFont,
                )

            case let .heading(text):
                controls[.row(index)] = child("STATIC", text, style: 0x80, font: headingFont)

            case let .picker(id, label, items, selected):
                controls[.label(index)] = child("STATIC", label, style: 0x80, tone: .secondary)
                // CBS_DROPDOWNLIST | WS_VSCROLL | WS_TABSTOP; the height is the dropped list's.
                let combo = child("COMBOBOX", nil, style: 0x0003 | 0x0020_0000 | 0x0001_0000, id: id, height: 240)
                fill(combo, items, selected: selected)
                controls[.row(index)] = combo

            case let .check(id, title, checked, enabled):
                // BS_AUTOCHECKBOX | WS_TABSTOP
                let box = child("BUTTON", title, style: 0x0003 | 0x0001_0000, id: id)
                SendMessageW(box, UINT(BM_SETCHECK), WPARAM(checked ? 1 : 0), 0)
                EnableWindow(box, enabled)
                controls[.row(index)] = box

            case let .progress(fraction):
                let bar = child(PROGRESS_CLASSW, nil, style: 0)
                SendMessageW(bar, UINT(PBM_SETRANGE32), 0, 1_000)
                SendMessageW(bar, UINT(PBM_SETPOS), Self.permille(fraction), 0)
                controls[.row(index)] = bar

            case let .link(id, title):
                controls[.row(index)] = child("BUTTON", title, style: 0x0001_0000, id: id)

            case let .slider(slider):
                controls[.label(index)] = child("STATIC", slider.label, style: 0x80, tone: .secondary)
                // TBS_NOTICKS | WS_TABSTOP
                let trackbar = child(TRACKBAR_CLASSW, nil, style: 0x0010 | 0x0001_0000, id: slider.id)
                SendMessageW(trackbar, UINT(TBM_SETRANGEMIN), 0, 0)
                SendMessageW(trackbar, UINT(TBM_SETRANGEMAX), 1, LPARAM(slider.maximum))
                SendMessageW(trackbar, UINT(TBM_SETPAGESIZE), 0, LPARAM(max(1, slider.maximum / 10)))
                SendMessageW(trackbar, UINT(TBM_SETPOS), 1, LPARAM(slider.position))
                EnableWindow(trackbar, slider.enabled)
                controls[.row(index)] = trackbar
                controls[.value(index)] = child(
                    "STATIC",
                    "\(slider.position)",
                    style: 0x80 | 0x2 /* SS_RIGHT */,
                    tone: .secondary,
                )
            }
        }
        for button in page.buttons {
            // BS_DEFPUSHBUTTON or BS_PUSHBUTTON, WS_TABSTOP
            let style: DWORD = (button.isDefault ? 0x0001 : 0x0000) | 0x0001_0000
            let made = child("BUTTON", button.title, style: style, id: button.id)
            EnableWindow(made, button.enabled)
            controls[.button(button.id)] = made
        }
        controls[.hint] = child("STATIC", page.hint, style: 0x80, tone: .secondary)
    }

    private func update(_ page: Page) {
        for (index, row) in page.rows.enumerated() {
            guard let control = controls[.row(index)] else {
                continue
            }
            let old = self.page?.rows[index]
            switch row {
            case let .text(text, tone):
                setText(control, text)
                if tones[UInt(bitPattern: control)] != tone {
                    tones[UInt(bitPattern: control)] = tone
                    InvalidateRect(control, nil, true)
                }

            case let .heading(text):
                setText(control, text)

            case let .picker(_, label, items, selected):
                if let labelControl = controls[.label(index)] {
                    setText(labelControl, label)
                }
                if case let .picker(_, _, oldItems, _)? = old, oldItems == items {
                    SendMessageW(control, UINT(CB_SETCURSEL), WPARAM(bitPattern: Int64(selected ?? -1)), 0)
                } else {
                    fill(control, items, selected: selected)
                }

            case let .check(_, title, checked, enabled):
                setText(control, title)
                SendMessageW(control, UINT(BM_SETCHECK), WPARAM(checked ? 1 : 0), 0)
                EnableWindow(control, enabled)

            case let .progress(fraction):
                SendMessageW(control, UINT(PBM_SETPOS), Self.permille(fraction), 0)

            case let .link(_, title):
                setText(control, title)

            case let .slider(slider):
                if let labelControl = controls[.label(index)] {
                    setText(labelControl, slider.label)
                }
                // Only a changed model value moves the thumb, so a drag in progress isn't undone.
                if case let .slider(oldSlider)? = old, oldSlider.position != slider.position {
                    SendMessageW(control, UINT(TBM_SETPOS), 1, LPARAM(slider.position))
                    if let value = controls[.value(index)] {
                        setText(value, "\(slider.position)")
                    }
                }
                EnableWindow(control, slider.enabled)
            }
        }
        for button in page.buttons {
            guard let control = controls[.button(button.id)] else {
                continue
            }
            setText(control, button.title)
            EnableWindow(control, button.enabled)
        }
        if let hint = controls[.hint] {
            setText(hint, page.hint)
        }
    }

    /// Stack the rows top-down; buttons along the bottom right (or after the rows), the hint at the left.
    private func layout(_ page: Page) -> Int32 {
        var client = RECT()
        GetClientRect(parent, &client)
        let margin = scale(placement == .bottom ? 22 : 16), gap = scale(placement == .bottom ? 9 : 6)
        let width = client.right - 2 * margin
        let labelWidth = scale(placement == .bottom ? 140 : 90), valueWidth = scale(40)
        var y = margin
        for (index, row) in page.rows.enumerated() {
            guard let control = controls[.row(index)] else {
                continue
            }
            switch row {
            case let .text(text, tone):
                // A strong line starts a group (a display in the flyout); set it apart from the one before.
                if tone == .strong, index > 0 {
                    y += gap * 2
                }
                let height = textHeight(text, font: tone == .strong ? strongFont : bodyFont, width: width)
                move(control, margin, y, width, height)
                y += height + gap

            case let .heading(text):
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
                SetWindowPos(
                    control,
                    nil,
                    margin + labelWidth,
                    y,
                    width - labelWidth,
                    scale(240),
                    UINT(SWP_NOZORDER | SWP_NOACTIVATE),
                )
                y += fieldHeight + gap

            case .check:
                move(control, margin, y, width, scale(22))
                y += scale(22) + gap

            case .progress:
                move(control, margin, y, width, scale(8))
                y += scale(8) + gap

            case let .link(_, title):
                move(control, margin, y, textWidth(title) + scale(24), scale(26))
                y += scale(26) + gap / 2

            case .slider:
                let height = scale(26), labelHeight = textHeight("Ag", font: bodyFont, width: labelWidth)
                if let label = controls[.label(index)] {
                    move(
                        label,
                        margin,
                        y + (height - labelHeight) / 2,
                        labelWidth,
                        labelHeight,
                    )
                }
                move(control, margin + labelWidth, y, width - labelWidth - valueWidth, height)
                if let value = controls[.value(index)] {
                    move(value, margin + width - valueWidth, y + (height - labelHeight) / 2, valueWidth, labelHeight)
                }
                y += height + gap
            }
        }
        let buttonHeight = scale(28)
        let top: Int32 = switch placement {
        case .bottom:
            client.bottom - margin - buttonHeight

        case .afterRows:
            y + gap
        }
        var right = client.right - margin
        for button in page.buttons.reversed() {
            guard let control = controls[.button(button.id)] else {
                continue
            }
            let buttonWidth = max(scale(92), textWidth(button.title) + scale(28))
            move(control, right - buttonWidth, top, buttonWidth, buttonHeight)
            right -= buttonWidth + scale(8)
        }
        if let hint = controls[.hint] {
            let height = textHeight("Ag", font: bodyFont, width: width)
            move(hint, margin, top + (buttonHeight - height) / 2, max(0, right - margin - scale(8)), height)
        }
        return (page.buttons.isEmpty ? y : top + buttonHeight) + margin
    }

    // MARK: Controls

    private func child(
        _ className: String,
        _ text: String?,
        style: DWORD,
        id: Int32 = 0,
        tone: Tone = .primary,
        font: HFONT? = nil,
        height: Int32 = 20,
    ) -> HWND? {
        className
            .withWide { child(UnsafePointer($0), text, style: style, id: id, tone: tone, font: font, height: height) }
    }

    private func child(
        _ className: UnsafePointer<UInt16>,
        _ text: String?,
        style: DWORD,
        id: Int32 = 0,
        tone: Tone = .primary,
        font: HFONT? = nil,
        height: Int32 = 20,
    ) -> HWND? {
        // WS_CHILD | WS_VISIBLE
        let made = (text ?? "").withWide { title in
            CreateWindowExW(
                0,
                className,
                title,
                DWORD(0x4000_0000 | 0x1000_0000) | style,
                0,
                0,
                scale(100),
                scale(height),
                parent,
                HMENU(bitPattern: Int(id)),
                GetModuleHandleW(nil),
                nil,
            )
        }
        guard let made else {
            return nil
        }
        SendMessageW(made, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: font ?? bodyFont)), 1)
        tones[UInt(bitPattern: made)] = tone
        return made
    }

    private func makeFonts() {
        for font in [bodyFont, strongFont, headingFont] {
            if let font {
                DeleteObject(font)
            }
        }
        var metrics = NONCLIENTMETRICSW()
        metrics.cbSize = UINT(MemoryLayout<NONCLIENTMETRICSW>.size)
        SystemParametersInfoForDpi(UINT(SPI_GETNONCLIENTMETRICS), metrics.cbSize, &metrics, 0, dpi)
        bodyFont = CreateFontIndirectW(&metrics.lfMessageFont)
        var strong = metrics.lfMessageFont
        strong.lfWeight = 600
        strongFont = CreateFontIndirectW(&strong)
        var heading = metrics.lfMessageFont
        heading.lfHeight = Int32(Double(heading.lfHeight) * 1.5)
        heading.lfWeight = 600
        headingFont = CreateFontIndirectW(&heading)
    }

    private func fill(_ combo: HWND?, _ items: [String], selected: Int?) {
        guard let combo else {
            return
        }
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
        guard String(decoding: current.prefix(length), as: UTF16.self) != text else {
            return
        }
        _ = text.withWide { SetWindowTextW(control, $0) }
    }

    private func move(_ control: HWND, _ x: Int32, _ y: Int32, _ width: Int32, _ height: Int32) {
        SetWindowPos(control, nil, x, y, width, height, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
    }

    private func textHeight(_ text: String, font: HFONT?, width: Int32) -> Int32 {
        measure(text, font: font, width: width).bottom
    }

    private func measure(_ text: String, font: HFONT?, width: Int32, singleLine: Bool = false) -> RECT {
        var rect = RECT(left: 0, top: 0, right: width, bottom: 0)
        guard let deviceContext = GetDC(parent) else {
            return rect
        }
        defer { ReleaseDC(parent, deviceContext) }
        let old = SelectObject(deviceContext, font)
        defer { SelectObject(deviceContext, old) }
        var characters = wide(text.isEmpty ? " " : text)
        // DT_CALCRECT | DT_NOPREFIX, wrapping unless one line is asked for.
        let format = UINT(0x400 | 0x800) | (singleLine ? UINT(0x20) : UINT(0x10))
        DrawTextW(deviceContext, &characters, -1, &rect, format)
        return rect
    }
}
#endif
