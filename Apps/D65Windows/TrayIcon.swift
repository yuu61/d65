#if os(Windows)
import D65Agent
import D65WindowsRuntime
import Foundation
import WinSDK

/// The ring-and-dot mark at tray size, computed per pixel with 4×4 supersampling (GDI shapes have
/// no anti-aliasing). Idle is a ring; holding fills its centre; stale dots the ring; an error adds
/// an exclamation mark. Ink is white on a dark taskbar and near-black on a light one.
enum TrayGlyph {
    /// The colour the mark is drawn in, each channel from 0 to 255.
    struct Ink {
        let r: UInt32
        let g: UInt32
        let b: UInt32
    }

    /// The mark's dimensions in pixels at one icon size: the icon's side, the ring's radius and
    /// its stroke width.
    private struct Geometry {
        let side: Double
        let radius: Double
        let stroke: Double
    }

    static func icon(for summary: AgentSummary) -> HICON? {
        let size = GetSystemMetricsForDpi(Int32(SM_CXSMICON), GetDpiForSystem())
        return icon(for: summary, size: max(16, size), dark: !taskbarIsLight())
    }

    static func icon(for summary: AgentSummary, size: Int32, dark: Bool) -> HICON? {
        let pixels = render(
            summary,
            size: Int(size),
            ink: dark ? Ink(r: 255, g: 255, b: 255) : Ink(r: 26, g: 26, b: 26),
        )
        var header = BITMAPINFO()
        header.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        header.bmiHeader.biWidth = size
        header.bmiHeader.biHeight = -size // top-down rows
        header.bmiHeader.biPlanes = 1
        header.bmiHeader.biBitCount = 32
        header.bmiHeader.biCompression = DWORD(0) // BI_RGB
        var bits: UnsafeMutableRawPointer?
        let screen = GetDC(nil)
        let color = CreateDIBSection(screen, &header, UINT(0) /* DIB_RGB_COLORS */, &bits, nil, 0)
        ReleaseDC(nil, screen)
        guard let color, let bits else {
            return nil
        }
        pixels.withUnsafeBytes { UnsafeMutableRawBufferPointer(start: bits, count: $0.count).copyMemory(from: $0) }
        // A 32-bit icon's alpha decides; the 1-bit mask must still exist, rows padded to 16 bits.
        let maskBytes = [UInt8](repeating: 0, count: Int((size + 15) / 16 * 2 * size))
        let mask = maskBytes.withUnsafeBytes { CreateBitmap(size, size, 1, 1, $0.baseAddress) }
        var info = ICONINFO(fIcon: true, xHotspot: 0, yHotspot: 0, hbmMask: mask, hbmColor: color)
        let icon = CreateIconIndirect(&info)
        DeleteObject(color)
        if let mask {
            DeleteObject(mask)
        }
        return icon
    }

    /// BGRA pixels, straight alpha, top row first.
    static func render(_ summary: AgentSummary, size: Int, ink: Ink) -> [UInt32] {
        let side = Double(size), centre = side / 2
        let radius = side * 0.36, stroke = max(1.6, side * 0.115)
        let geometry = Geometry(side: side, radius: radius, stroke: stroke)
        var pixels = [UInt32](repeating: 0, count: size * size)
        for y in 0 ..< size {
            for x in 0 ..< size {
                var covered = 0
                for subY in 0 ..< 4 {
                    for subX in 0 ..< 4 {
                        let dx = Double(x) + (Double(subX) + 0.5) / 4 - centre
                        let dy = Double(y) + (Double(subY) + 0.5) / 4 - centre
                        if inside(dx, dy, summary: summary, geometry: geometry) {
                            covered += 1
                        }
                    }
                }
                guard covered > 0 else {
                    continue
                }
                let alpha = UInt32((Double(covered) / 16 * 255).rounded())
                pixels[y * size + x] = alpha << 24 | ink.r << 16 | ink.g << 8 | ink.b
            }
        }
        return pixels
    }

    /// `SystemUsesLightTheme` is what the taskbar follows (apps follow `AppsUseLightTheme`).
    static func taskbarIsLight() -> Bool {
        var value: DWORD = 0
        var size = DWORD(MemoryLayout<DWORD>.size)
        let status = "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize".withWide { key in
            "SystemUsesLightTheme".withWide { name in
                RegGetValueW(
                    Registry.currentUser,
                    key,
                    name,
                    DWORD(0x0000_0010) /* RRF_RT_REG_DWORD */,
                    nil,
                    &value,
                    &size,
                )
            }
        }
        return status == ERROR_SUCCESS && value != 0
    }

    private static func inside(_ dx: Double, _ dy: Double, summary: AgentSummary, geometry: Geometry) -> Bool {
        let side = geometry.side, radius = geometry.radius, stroke = geometry.stroke
        let distance = (dx * dx + dy * dy).squareRoot()
        var ring = abs(distance - radius) <= stroke / 2
        switch summary {
        case .idle:
            return ring

        case .holding:
            return ring || distance <= side * 0.15

        case .stale:
            // Eight dashes around the ring, starting at the top.
            let turn = (atan2(dx, -dy) / (2 * .pi) + 1).truncatingRemainder(dividingBy: 1)
            ring = ring && (turn * 8).truncatingRemainder(dividingBy: 1) < 0.55
            return ring

        case .error:
            let bar = abs(dx) <= stroke / 2 && dy >= -side * 0.2 && dy <= side * 0.04
            let dot = (dx * dx + (dy - side * 0.15) * (dy - side * 0.15)).squareRoot() <= stroke * 0.62
            return ring || bar || dot
        }
    }
}

enum Registry {
    /// HKEY_CURRENT_USER, which C defines as the sign-extended constant 0x80000001.
    static let currentUser = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))
}

/// The notification-area icon: the Mac menu bar's ring, drawn for the taskbar's light or dark theme.
@MainActor
final class TrayIcon {
    /// Sent to the owner window for clicks on the icon.
    static let callbackMessage = UINT(WM_APP + 1)

    private static let identifier: UINT = 1

    private(set) var summary: AgentSummary = .idle
    private(set) var tip = "D65"

    private let window: HWND
    private var icon: HICON?
    private var added = false

    init(window: HWND) {
        self.window = window
    }

    /// Copy `text` into a fixed WCHAR array, truncated to fit with its NUL.
    private static func copy(_ text: String, into tuple: inout some Any) {
        withUnsafeMutableBytes(of: &tuple) { raw in
            let units = raw.bindMemory(to: UInt16.self)
            let characters = Array(text.utf16.prefix(units.count - 1))
            for index in characters.indices {
                units[index] = characters[index]
            }
            units[characters.count] = 0
        }
    }

    /// Add the icon, or add it again after Explorer restarted (the "TaskbarCreated" message).
    func show() {
        added = false
        update(summary: summary, tip: tip)
    }

    func update(summary: AgentSummary, tip: String) {
        self.summary = summary
        self.tip = tip
        let newIcon = TrayGlyph.icon(for: summary)
        var data = notifyData()
        // NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP
        data.uFlags = UINT(0x1 | 0x2 | 0x4 | 0x80)
        data.uCallbackMessage = Self.callbackMessage
        data.hIcon = newIcon
        Self.copy(tip, into: &data.szTip)
        if added {
            Shell_NotifyIconW(DWORD(NIM_MODIFY), &data)
        } else if Shell_NotifyIconW(DWORD(NIM_ADD), &data) {
            added = true
            data.uVersion = UINT(NOTIFYICON_VERSION_4)
            Shell_NotifyIconW(DWORD(NIM_SETVERSION), &data)
        }
        if let icon {
            DestroyIcon(icon)
        }
        icon = newIcon
    }

    func remove() {
        guard added else {
            return
        }
        var data = notifyData()
        Shell_NotifyIconW(DWORD(NIM_DELETE), &data)
        added = false
    }

    private func notifyData() -> NOTIFYICONDATAW {
        var data = NOTIFYICONDATAW()
        data.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        data.hWnd = window
        data.uID = Self.identifier
        return data
    }
}
#endif
