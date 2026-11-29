#if os(macOS)
import os

/// Unified-log categories for the Mac host. Read them with
/// `log stream --predicate 'subsystem == "dev.tinnci.d65"' --level info`.
///
/// Levels: `notice` for things that happened once and should survive on disk (launch, quit,
/// corrections, sessions); `info` for context that helps explain a later error; `debug` for
/// per-sample and per-frame detail; `error` when an operation failed; `fault` for a broken invariant.
/// Display names, IDs, states and error codes are public; phone names and paths stay private.
public enum Log {
    /// The subsystem every category below logs under; the same as the Mac app's bundle identifier.
    public static let subsystem = "dev.tinnci.d65"
    /// Launch, quit and the login item.
    public static let lifecycle = Logger(subsystem: subsystem, category: "lifecycle")
    /// Displays coming online and going offline.
    public static let display = Logger(subsystem: subsystem, category: "display")
    /// Corrections held, released, kept, removed, restored or found stale.
    public static let correction = Logger(subsystem: subsystem, category: "correction")
    /// DDC/CI reads and writes of the monitor's own settings.
    public static let ddc = Logger(subsystem: subsystem, category: "ddc")
    /// A calibration session from start to outcome: placement, patches and passes.
    public static let session = Logger(subsystem: subsystem, category: "session")
    /// The probe listener and the probe's connection.
    public static let network = Logger(subsystem: subsystem, category: "network")
    /// Files on disk: kept corrections, imported primary spectra and session records.
    public static let store = Logger(subsystem: subsystem, category: "store")
}
#endif
