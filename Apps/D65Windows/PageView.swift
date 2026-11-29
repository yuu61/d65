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

    enum Slot: Hashable { case row(Int), label(Int), value(Int), button(Int32), hint }

    private(set) var page: Page?
    private(set) var dpi: UINT

    let parent: HWND
    let placement: ButtonPlacement
    var controls: [Slot: HWND] = [:]
    var tones: [UInt: Tone] = [:]
    private(set) var bodyFont: HFONT?
    private(set) var strongFont: HFONT?
    private(set) var headingFont: HFONT?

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

    func setText(_ control: HWND, _ text: String) {
        var length = Int(GetWindowTextLengthW(control)) + 1
        var current = [UInt16](repeating: 0, count: length)
        length = Int(GetWindowTextW(control, &current, Int32(length)))
        guard String(decoding: current.prefix(length), as: UTF16.self) != text else {
            return
        }
        _ = text.withWide { SetWindowTextW(control, $0) }
    }

    // MARK: Controls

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
}
#endif
