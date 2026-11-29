import D65Agent
import D65Core
import Foundation

/// ΔE to one decimal: the sensor is relative evidence, not a colourimeter.
public enum StatusText {
    /// A white error for display, to one decimal; an en dash when it is missing or not finite.
    public static func deltaE(_ value: Double?) -> String {
        guard let value, value.isFinite else {
            return "–"
        }
        return String(format: "%.1f", value)
    }

    /// How long ago `date` was, in words and in the user's locale, such as “2 hours ago”.
    public static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }
}

/// How a display's state reads in a menu, the same on every desktop app.
public extension DisplayStatus {
    /// The display's one-line state. An error comes first, then not calibrated, stale, turned off
    /// and previewing; otherwise the corrected white error and how long ago the correction was kept.
    var statusLine: String {
        if let error {
            return error
        }
        guard let correction else {
            return display.isBuiltin ? "Not calibrated · built-in" : "Not calibrated"
        }
        if let stale {
            return "Stale · \(stale.description)"
        }
        let metric = (correction.metric ?? .ciede2000).label
        switch hold {
        case .paused:
            return "Correction off · \(metric) \(StatusText.deltaE(correction.deltaE)) when on"

        case .previewing:
            return "Previewing"

        default:
            let viewer = correction.viewerObserver.map { " for \($0.rawValue)" } ?? ""
            let age = StatusText.relative(correction.createdAt)
            return "Corrected\(viewer) · \(metric) \(StatusText.deltaE(correction.deltaE)) · \(age)"
        }
    }

    /// A caution under the status line, when the guard can't confirm the monitor's settings.
    var note: String? {
        caution.map { "Can’t verify monitor settings: \($0.lowercased())" }
    }
}
