import Foundation

/// An online display as the agent and the session flow choose, label and key it.
/// Each platform fills it from its own display list.
public struct DisplayInfo: Identifiable, Hashable, Sendable {
    /// The platform's handle for the display right now: a `CGDirectDisplayID` on macOS, the GDI
    /// number in `\\.\DISPLAYn` on Windows. It can change when displays reconnect; `identity` doesn't.
    public let id: UInt32
    /// What corrections are stored under: the display UUID on macOS, the target's device path on Windows.
    public let identity: String
    public let name: String
    public let isBuiltin: Bool
    public let width: Int
    public let height: Int
    public let refreshRate: Double

    public var modeSignature: String {
        Self.modeSignature(width: width, height: height, refreshRate: refreshRate)
    }

    public init(
        id: UInt32,
        identity: String,
        name: String,
        isBuiltin: Bool,
        width: Int,
        height: Int,
        refreshRate: Double,
    ) {
        self.id = id
        self.identity = identity
        self.name = name
        self.isBuiltin = isBuiltin
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
    }

    /// The mode a kept correction belongs to: pixel dimensions and rounded refresh rate. HDR, chroma
    /// and range are not part of it, so a matching signature is not proof the correction is valid.
    public static func modeSignature(width: Int, height: Int, refreshRate: Double) -> String {
        "\(width)×\(height)@\(Int(refreshRate.rounded()))"
    }

    /// The display D65 is for: the first external one, whatever the main display is.
    public static func preferred(in displays: [DisplayInfo]) -> DisplayInfo? {
        displays.first { !$0.isBuiltin } ?? displays.first
    }
}
