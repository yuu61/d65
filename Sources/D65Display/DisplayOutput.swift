import D65Core
import Foundation

/// A platform transfer-table call that failed, with the platform's error code. Any failed write may
/// have changed the display partly, so the engine treats it as an output failure and restores.
public enum DisplayOutputError: Error, Equatable {
    case readFailed(Int32)
    case writeFailed(Int32)
}

/// The output mode a calibration belongs to.
///
/// Apple keys its stored calibration on attributes of the Apple TV output mode
/// — dynamic range, chroma subsampling, RGB range, resolution, refresh rate —
/// not on the television's own picture preset. Reproduced here so that
/// calibrations do not leak across modes.
public struct DisplayModeKey: Codable, Hashable, Sendable {
    public enum DynamicRange: String, Codable, Hashable, Sendable {
        case sdr = "sdr"
        case hdr10 = "hdr10"
        case dolbyVision = "dolbyVision"
    }

    public enum Chroma: String, Codable, Hashable, Sendable {
        case ycbcr420 = "ycbcr420"
        case ycbcr422 = "ycbcr422"
        case ycbcr444 = "ycbcr444"
        case rgbLimited = "rgbLimited"
        case rgbFull = "rgbFull"
    }

    public var width: Int
    public var height: Int
    public var refreshRate: Double
    public var dynamicRange: DynamicRange
    public var chroma: Chroma

    /// Stable key for persistence, e.g. `1920x1080@60-sdr-ycbcr420`.
    public var storageKey: String {
        let rate = refreshRate.rounded() == refreshRate
            ? String(Int(refreshRate))
            : String(format: "%.2f", refreshRate)
        return "\(width)x\(height)@\(rate)-\(dynamicRange.rawValue)-\(chroma.rawValue)"
    }

    public init(
        width: Int,
        height: Int,
        refreshRate: Double,
        dynamicRange: DynamicRange,
        chroma: Chroma,
    ) {
        self.width = width
        self.height = height
        self.refreshRate = refreshRate
        self.dynamicRange = dynamicRange
        self.chroma = chroma
    }
}

/// A `DisplayOutput` that does nothing, useful for previews and tests.
public struct NullDisplayOutput: DisplayOutput {
    public init() {
        // Nothing to set up: this output keeps no state.
    }

    public func apply(_: RGBGains) {
        // Discards the gains: no display is driven.
    }

    public func reset() {
        // Nothing was applied, so there is nothing to undo.
    }
}

public struct DDCValue: Sendable, Equatable {
    public let current: UInt16
    public let maximum: UInt16

    public init(current: UInt16, maximum: UInt16) {
        self.current = current
        self.maximum = maximum
    }
}

/// A snapshot of a display's current transfer tables.
public struct DisplayTransferSnapshot: Sendable {
    public let displayID: UInt32
    public let red: [Double]
    public let green: [Double]
    public let blue: [Double]

    public var count: Int {
        red.count
    }

    public var isEmpty: Bool {
        red.isEmpty
    }

    public init(displayID: UInt32, red: [Double], green: [Double], blue: [Double]) {
        self.displayID = displayID
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// Applies a correction to the display output.
///
/// Implementations are responsible for the transport (render-server matrix,
/// ICC profile, DDC/CI), never for the colour maths.
public protocol DisplayOutput: Sendable {
    func apply(_ gains: RGBGains) throws
    func reset() throws
}
