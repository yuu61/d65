import D65Core
import D65Display
import Foundation

/// Holds one display's correction after a session, outside the engine.
///
/// The engine always restores what it changed; keeping a result is a separate, explicit step owned by a
/// long-lived agent. macOS reverts the table when this process exits, which is the crash-safe default.
@MainActor
public final class CorrectionHold {
    public enum State: String, Sendable, Equatable {
        case inactive = "inactive"
        /// Applied while the user reviews it; not yet stored.
        case previewing = "previewing"
        case held = "held"
        /// Correction known but temporarily not applied (user toggle or before recalibrating).
        case paused = "paused"
    }

    /// Whether a correction is on the display, and in which role.
    public private(set) var state: State = .inactive
    /// The correction in hand, also while it is paused; nil when inactive.
    public private(set) var gains: RGBGains?
    /// The display gamma the gains were last written with.
    public private(set) var gamma: Double = 2.2

    private let backend: any TransferTableBackend
    private var transaction: TransferTableTransaction?

    /// A hold over one display's transfer table. Nothing is read or written until the first
    /// correction is applied; that write captures the table as the original.
    public init(backend: any TransferTableBackend) {
        self.backend = backend
    }

    /// Put a session's result on the display for review. It is not kept until `keep()`.
    public func preview(_ gains: RGBGains, gamma: Double) throws {
        try apply(gains, gamma: gamma, as: .previewing)
    }

    /// Put a kept correction on the display, scaling the original table, not what is showing.
    public func hold(_ gains: RGBGains, gamma: Double) throws {
        try apply(gains, gamma: gamma, as: .held)
    }

    /// Promote a preview to a held correction.
    public func keep() {
        if state == .previewing {
            state = .held
        }
    }

    /// Paused keeps the correction in memory and shows the original table.
    public func setPaused(_ paused: Bool) throws {
        guard let gains else {
            return
        }
        if paused {
            guard state == .held || state == .previewing else {
                return
            }
            try restoreBaseline()
            state = .paused
        } else if state == .paused {
            try apply(gains, gamma: gamma, as: .held)
        }
    }

    /// Show the original while comparing, without changing the stored state.
    public func showOriginal(_ original: Bool) throws {
        guard let gains, state == .held || state == .previewing else {
            return
        }
        if original {
            try restoreBaseline()
        } else {
            try writeGains(gains, gamma: gamma)
        }
    }

    /// Write the correction again after the system may have reset the table (reconnect, mode change).
    public func reassert() throws {
        guard let gains, state == .held || state == .previewing else {
            return
        }
        try restoreBaseline()
        try writeGains(gains, gamma: gamma)
    }

    /// Restore the display and forget the correction.
    public func release() throws {
        defer {
            state = .inactive
            gains = nil
        }
        try restoreBaseline()
    }

    private func apply(_ gains: RGBGains, gamma: Double, as next: State) throws {
        try writeGains(gains, gamma: gamma)
        self.gains = gains
        self.gamma = gamma
        state = next
    }

    private func writeGains(_ gains: RGBGains, gamma: Double) throws {
        if transaction == nil {
            let transaction = TransferTableTransaction(backend: backend)
            try transaction.begin()
            self.transaction = transaction
        }
        try transaction?.setCumulativeGains(gains, gamma: gamma)
    }

    private func restoreBaseline() throws {
        guard let transaction else {
            return
        }
        self.transaction = nil
        try transaction.restore()
    }
}
