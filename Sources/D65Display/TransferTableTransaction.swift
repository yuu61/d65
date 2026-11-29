import D65Core
import Foundation

public protocol TransferTableBackend: Sendable {
    func probe() throws -> DisplayTransferSnapshot
    func restore(_ snapshot: DisplayTransferSnapshot) throws
}

public enum TransferTransactionError: Error { case alreadyStarted, notStarted }

/// Owns a baseline once, and resolves every cumulative correction against that baseline.
@MainActor
public final class TransferTableTransaction {
    private let backend: any TransferTableBackend
    private var baseline: DisplayTransferSnapshot?
    private var changed = false

    /// A transaction over `backend`'s tables. Nothing is read or written until `begin()`.
    public init(backend: any TransferTableBackend) {
        self.backend = backend
    }

    /// Captures the display's current tables as the baseline. Throws `alreadyStarted` while a
    /// baseline is held, and the backend's error when the tables cannot be read.
    public func begin() throws {
        guard baseline == nil else {
            throw TransferTransactionError.alreadyStarted
        }
        baseline = try backend.probe()
        changed = false
    }

    /// Writes the baseline tables scaled so that linear light changes by `gains`, for a display of the
    /// given `gamma`. The gains are cumulative: each call replaces the last correction instead of
    /// compounding it. Throws `notStarted` before `begin()`, and the backend's error when the write fails.
    public func setCumulativeGains(_ gains: RGBGains, gamma: Double) throws {
        guard let baseline else {
            throw TransferTransactionError.notStarted
        }
        let table = DisplayTransferSnapshot(
            displayID: baseline.displayID,
            red: GammaTable.scaledLinear(baseline.red, by: gains.r, gamma: gamma),
            green: GammaTable.scaledLinear(baseline.green, by: gains.g, gamma: gamma),
            blue: GammaTable.scaledLinear(baseline.blue, by: gains.b, gamma: gamma),
        )
        changed = true // Even a failed backend write may have partially changed the display.
        try backend.restore(table)
    }

    /// Ends the transaction, writing the baseline back if any correction was attempted. Does nothing
    /// when no transaction is open. If the write fails the baseline is kept, so the call can be retried.
    public func restore() throws {
        guard let baseline else {
            return
        }
        if changed {
            try backend.restore(baseline)
        }
        self.baseline = nil
        changed = false
    }
}
