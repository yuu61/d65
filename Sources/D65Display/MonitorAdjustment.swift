import Foundation

/// Continuous hardware controls exposed in the menu bar. Values use the monitor's own range.
public enum MonitorAdjustment: UInt8, CaseIterable, Sendable {
    case brightness = 0x10
    case contrast = 0x12
    case volume = 0x62

    public var title: String {
        switch self {
        case .brightness:
            "Brightness"

        case .contrast:
            "Contrast"

        case .volume:
            "Volume"
        }
    }

    public func read(from display: DDCDisplay) -> DDCValue? {
        read(using: { display.read($0) })
    }

    /// A bus acknowledgement alone doesn't establish that the monitor accepted the setting.
    public func set(_ requested: UInt16, maximum: UInt16, on display: DDCDisplay) throws -> DDCValue {
        try set(requested, maximum: maximum, write: { display.write($0, value: $1) }, read: { display.read($0) })
    }

    /// The same check over any DDC/CI transport, given its VCP read: a value outside the monitor's
    /// own range is no reading.
    public func read(using readVCP: (UInt8) -> DDCValue?) -> DDCValue? {
        guard
            let value = readVCP(rawValue), value.maximum > 0,
            value.current <= value.maximum
        else {
            return nil
        }
        return value
    }

    /// The same write-and-verify over any DDC/CI transport.
    public func set(
        _ requested: UInt16,
        maximum: UInt16,
        write writeVCP: (UInt8, UInt16) -> Bool,
        read readVCP: (UInt8) -> DDCValue?,
    ) throws -> DDCValue {
        guard maximum > 0 else {
            throw AdjustmentError.unavailable
        }
        let target = min(requested, maximum)
        guard writeVCP(rawValue, target) else {
            throw AdjustmentError.writeFailed
        }
        guard let actual = read(using: readVCP) else {
            throw AdjustmentError.unverified
        }
        guard actual.current == target else {
            throw AdjustmentError.notAccepted(actual)
        }
        return actual
    }
}

public enum AdjustmentError: Error, Sendable {
    case unavailable, writeFailed, unverified
    case notAccepted(DDCValue)
}
