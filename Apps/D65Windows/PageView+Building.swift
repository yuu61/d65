#if os(Windows)
import D65WindowsRuntime
import WinSDK

/// Making the controls for a page, and updating them in place while the page keeps its shape.
extension PageView {
    private static func permille(_ fraction: Double) -> WPARAM {
        guard fraction.isFinite else {
            return 0
        }
        return WPARAM(max(0, min(1_000, (fraction * 1_000).rounded())))
    }

    func build(_ page: Page) {
        for control in controls.values {
            DestroyWindow(control)
        }
        controls = [:]
        tones = [:]
        for (index, row) in page.rows.enumerated() {
            build(row, at: index)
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

    func update(_ page: Page) {
        for (index, row) in page.rows.enumerated() {
            guard let control = controls[.row(index)] else {
                continue
            }
            update(control, to: row, from: self.page?.rows[index], at: index)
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

    /// The controls for the row at `index`, in the order Tab moves through them.
    private func build(_ row: Row, at index: Int) {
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
            buildSlider(slider, at: index)
        }
    }

    /// A slider row's label, track and value.
    private func buildSlider(_ slider: Slider, at index: Int) {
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

    /// Show `row` in the controls of the row at `index`; `old` is the row they show now.
    private func update(_ control: HWND, to row: Row, from old: Row?, at index: Int) {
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
            updateLabel(at: index, to: label)
            updateItems(control, items, selected: selected, from: old)

        case let .check(_, title, checked, enabled):
            setText(control, title)
            SendMessageW(control, UINT(BM_SETCHECK), WPARAM(checked ? 1 : 0), 0)
            EnableWindow(control, enabled)

        case let .progress(fraction):
            SendMessageW(control, UINT(PBM_SETPOS), Self.permille(fraction), 0)

        case let .link(_, title):
            setText(control, title)

        case let .slider(slider):
            updateLabel(at: index, to: slider.label)
            updateSlider(control, to: slider, from: old, at: index)
        }
    }

    /// The label of the picker or slider row at `index`.
    private func updateLabel(at index: Int, to label: String) {
        if let labelControl = controls[.label(index)] {
            setText(labelControl, label)
        }
    }

    /// A picker's items: only its selection when they are the ones it shows, otherwise all of them again.
    private func updateItems(_ control: HWND, _ items: [String], selected: Int?, from old: Row?) {
        if case let .picker(_, _, oldItems, _)? = old, oldItems == items {
            SendMessageW(control, UINT(CB_SETCURSEL), WPARAM(bitPattern: Int64(selected ?? -1)), 0)
        } else {
            fill(control, items, selected: selected)
        }
    }

    /// A slider's thumb and value, and whether it can be moved.
    private func updateSlider(_ control: HWND, to slider: Slider, from old: Row?, at index: Int) {
        // Only a changed model value moves the thumb, so a drag in progress isn't undone.
        if case let .slider(oldSlider)? = old, oldSlider.position != slider.position {
            SendMessageW(control, UINT(TBM_SETPOS), 1, LPARAM(slider.position))
            if let value = controls[.value(index)] {
                setText(value, "\(slider.position)")
            }
        }
        EnableWindow(control, slider.enabled)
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
}
#endif
