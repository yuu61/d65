#if os(macOS)
// swiftlint:disable:next unused_import - the analyzer sees CGDisplayCreateUUIDFromDisplayID through another file
import AppKit
import CoreGraphics
import D65Display

/// Keeps blocking DDC exchanges off the UI thread and drains them before calibration starts.
public actor TrayMonitorControl {
    private var suspended = false

    /// Starts ready to read and write; `setSuspended(true)` pauses it for a session.
    public init() {
        // Nothing to set up: endpoints are looked up through `DDCRegistry.shared` on every call.
    }

    /// While suspended, `read` returns nothing and `set` throws. Because the actor runs one call at
    /// a time, this returns only after any exchange already in flight has finished.
    public func setSuspended(_ value: Bool) {
        suspended = value
    }

    /// The current value and range of every hardware control (brightness, contrast, volume) that
    /// answers. Empty while suspended, when the display is offline or asleep, when `displayID` no
    /// longer belongs to the display with `identity`, or when it has no DDC/CI endpoint.
    public func read(displayID: UInt32, identity: String) -> [MonitorAdjustment: DDCValue] {
        guard
            !suspended, matches(displayID, identity: identity),
            let endpoint = DDCDisplay.matching(displayID: displayID)
        else {
            return [:]
        }
        var values: [MonitorAdjustment: DDCValue] = [:]
        for control in MonitorAdjustment.allCases {
            values[control] = control.read(from: endpoint)
        }
        return values
    }

    /// Writes one control, at most `maximum`, and returns what the monitor reports afterwards.
    /// Throws `AdjustmentError.unavailable` while suspended or when the display can't be reached
    /// (the cases where `read` is empty), and another `AdjustmentError` when the write fails or the
    /// monitor doesn't report the new value back.
    public func set(
        _ control: MonitorAdjustment,
        value: UInt16,
        maximum: UInt16,
        displayID: UInt32,
        identity: String,
    ) throws -> DDCValue {
        guard
            !suspended, matches(displayID, identity: identity),
            let endpoint = DDCDisplay.matching(displayID: displayID)
        else {
            throw AdjustmentError.unavailable
        }
        return try control.set(value, maximum: maximum, on: endpoint)
    }

    private func matches(_ displayID: UInt32, identity: String) -> Bool {
        guard
            CGDisplayIsOnline(displayID) != 0, CGDisplayIsAsleep(displayID) == 0,
            let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
            let actual = CFUUIDCreateString(nil, uuid)
        else {
            return false
        }
        return actual as String == identity
    }
}
#endif
