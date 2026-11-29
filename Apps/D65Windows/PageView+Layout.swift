#if os(Windows)
import D65WindowsRuntime
import WinSDK

/// Laying the page's controls out in the parent's client area.
extension PageView {
    /// The measures a page is laid out with, at the parent's DPI.
    private struct Metrics {
        let margin: Int32
        let gap: Int32
        /// The width of a row.
        let width: Int32
        /// The width of a picker's or a slider's label.
        let labelWidth: Int32
        /// The width of a slider's value.
        let valueWidth: Int32
    }

    func textWidth(_ text: String) -> Int32 {
        measure(text, font: bodyFont, width: 0, singleLine: true).right
    }

    /// Stack the rows top-down; buttons along the bottom right (or after the rows), the hint at the left.
    func layout(_ page: Page) -> Int32 {
        var client = RECT()
        GetClientRect(parent, &client)
        let margin = scale(placement == .bottom ? 22 : 16), gap = scale(placement == .bottom ? 9 : 6)
        let width = client.right - 2 * margin
        let labelWidth = scale(placement == .bottom ? 140 : 90), valueWidth = scale(40)
        let metrics = Metrics(margin: margin, gap: gap, width: width, labelWidth: labelWidth, valueWidth: valueWidth)
        var y = margin
        for (index, row) in page.rows.enumerated() {
            guard let control = controls[.row(index)] else {
                continue
            }
            y = place(control, row, at: index, top: y, metrics: metrics)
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

    /// Place the controls of the row at `index` from `top` down; returns where the next row starts.
    private func place(_ control: HWND, _ row: Row, at index: Int, top: Int32, metrics: Metrics) -> Int32 {
        let margin = metrics.margin, gap = metrics.gap, width = metrics.width
        var y = top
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
            y += placePicker(control, at: index, y: y, metrics: metrics) + gap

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
            y += placeSlider(control, at: index, y: y, metrics: metrics) + gap
        }
        return y
    }

    /// A picker row at `y`: the label at the left, centred on the field. Returns the row's height.
    private func placePicker(_ control: HWND, at index: Int, y: Int32, metrics: Metrics) -> Int32 {
        let margin = metrics.margin, width = metrics.width, labelWidth = metrics.labelWidth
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
        return fieldHeight
    }

    /// A slider row at `y`: the label at the left and the value at the right, both centred on the
    /// track. Returns the row's height.
    private func placeSlider(_ control: HWND, at index: Int, y: Int32, metrics: Metrics) -> Int32 {
        let margin = metrics.margin, width = metrics.width
        let labelWidth = metrics.labelWidth, valueWidth = metrics.valueWidth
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
        return height
    }

    // MARK: Controls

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
