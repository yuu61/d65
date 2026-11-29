#if os(Windows)
import WinSDK

/// What the patch overlay's next paint draws, and how GDI draws it: the patch, the phone's outline
/// with its sensor mark, the hint near the top, and the footer with its progress track.
struct OverlayFrame {
    /// A patch colour, each channel from 0 to 1.
    struct Colour {
        let r: Double
        let g: Double
        let b: Double
    }

    /// How one block of guidance text is set: its font size and weight, and whether it is centred.
    private struct TextStyle {
        let size: Int32
        let weight: Int32
        let centered: Bool
    }

    var fill = Colour(r: 0, g: 0, b: 0)
    var luminance = 0.0
    var outline: (width: Int32, height: Int32)?
    var hint: String?
    var footer: String?
    var fraction: Double?

    // MARK: Drawing (GDI)

    func draw(_ deviceContext: HDC, window: HWND) {
        var bounds = RECT()
        GetClientRect(window, &bounds)
        let background = CreateSolidBrush(colour(fill.r, fill.g, fill.b))
        FillRect(deviceContext, &bounds, background)
        DeleteObject(background)

        // Guidance ink stays low-contrast: GDI has no alpha, so blend it with the patch by hand.
        let mix = luminance > 0.5 ? (0.0, 0.5) : (1.0, 0.32)
        let ink = colour(
            fill.r + (mix.0 - fill.r) * mix.1,
            fill.g + (mix.0 - fill.g) * mix.1,
            fill.b + (mix.0 - fill.b) * mix.1,
        )
        SetBkMode(deviceContext, Int32(TRANSPARENT))
        SetTextColor(deviceContext, ink)

        if let outline {
            drawOutline(outline, on: deviceContext, bounds: bounds, ink: ink)
        }
        if let hint {
            let y = bounds.bottom * 9 / 100
            text(
                deviceContext,
                hint,
                in: RECT(left: 0, top: y - 20, right: bounds.right, bottom: y + 24),
                style: TextStyle(size: 24, weight: 600, centered: true),
            )
        }
        if let footer {
            drawFooter(footer, on: deviceContext, bounds: bounds, ink: ink, mix: mix)
        }
    }

    /// The phone's outline, centred, with the sensor mark at its top edge and a label above it.
    private func drawOutline(
        _ outline: (width: Int32, height: Int32),
        on deviceContext: HDC,
        bounds: RECT,
        ink: COLORREF,
    ) {
        let midX = (bounds.right - bounds.left) / 2, midY = (bounds.bottom - bounds.top) / 2
        let pen = CreatePen(Int32(PS_SOLID), 2, ink)
        let oldPen = SelectObject(deviceContext, pen)
        let oldBrush = SelectObject(deviceContext, GetStockObject(Int32(HOLLOW_BRUSH)))
        let left = midX - outline.width / 2, top = midY - outline.height / 2
        let radius = Int32(Double(outline.width) * 0.32)
        RoundRect(deviceContext, left, top, left + outline.width, top + outline.height, radius, radius)
        // The sensor sits at the top edge, on the screen side.
        let sensor = CreateSolidBrush(ink)
        var mark = RECT(
            left: midX - outline.width * 15 / 100,
            top: top + outline.height * 4 / 100,
            right: midX + outline.width * 15 / 100,
            bottom: top + outline.height * 4 / 100 + max(
                4,
                outline.height * 18 / 1_000,
            ),
        )
        FillRect(deviceContext, &mark, sensor)
        DeleteObject(sensor)
        SelectObject(deviceContext, oldBrush)
        SelectObject(deviceContext, oldPen)
        DeleteObject(pen)
        text(
            deviceContext,
            "Top edge here — sensor",
            in: RECT(left: 0, top: top - 34, right: bounds.right, bottom: top - 8),
            style: TextStyle(size: 15, weight: 400, centered: true),
        )
    }

    /// The footer line along the bottom edge and, when there is a fraction, the progress track under it.
    private func drawFooter(
        _ footer: String,
        on deviceContext: HDC,
        bounds: RECT,
        ink: COLORREF,
        mix: (Double, Double),
    ) {
        let bottom = bounds.bottom - 18
        text(
            deviceContext,
            footer,
            in: RECT(left: 24, top: bottom - 30, right: bounds.right - 24, bottom: bottom - 8),
            style: TextStyle(size: 14, weight: 400, centered: false),
        )
        if let fraction {
            let width = bounds.right - 48
            var track = RECT(left: 24, top: bottom - 2, right: 24 + width, bottom: bottom)
            let faint = CreateSolidBrush(colour(
                fill.r + (mix.0 - fill.r) * mix.1 * 0.25,
                fill.g + (mix.0 - fill.g) * mix.1 * 0.25,
                fill.b + (mix.0 - fill.b) * mix.1 * 0.25,
            ))
            FillRect(deviceContext, &track, faint)
            DeleteObject(faint)
            track.right = 24 + Int32(Double(width) * min(1, max(0, fraction)))
            let solid = CreateSolidBrush(ink)
            FillRect(deviceContext, &track, solid)
            DeleteObject(solid)
        }
    }

    private func colour(_ r: Double, _ g: Double, _ b: Double) -> COLORREF {
        func byte(_ v: Double) -> DWORD {
            DWORD(max(0, min(255, (v * 255).rounded())))
        }
        return byte(r) | byte(g) << 8 | byte(b) << 16
    }

    private func text(_ deviceContext: HDC, _ string: String, in rect: RECT, style: TextStyle) {
        let font = "Segoe UI".withWide { face in
            CreateFontW(
                -style.size,
                0,
                0,
                0,
                style.weight,
                0,
                0,
                0,
                DWORD(DEFAULT_CHARSET),
                DWORD(OUT_DEFAULT_PRECIS),
                DWORD(CLIP_DEFAULT_PRECIS),
                DWORD(CLEARTYPE_QUALITY),
                DWORD(DEFAULT_PITCH),
                face,
            )
        }
        let old = SelectObject(deviceContext, font)
        var area = rect
        var characters = wide(string)
        // DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX, plus DT_CENTER when centred.
        let format = UINT(0x20 | 0x4 | 0x800) | (style.centered ? UINT(0x1) : 0)
        DrawTextW(deviceContext, &characters, -1, &area, format)
        SelectObject(deviceContext, old)
        DeleteObject(font)
    }
}
#endif
