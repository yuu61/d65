#if os(Windows)
import Foundation

/// Where the Windows app keeps its files: `%LOCALAPPDATA%\D65`, the counterpart of the Mac's
/// `~/Library/Application Support/D65`. Ramps and corrections belong to this machine's displays,
/// so nothing here roams. `D65_DATA_DIR` overrides it, for trying the app without touching real data.
enum AppPaths {
    static let base: URL = {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["D65_DATA_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let local = environment["LOCALAPPDATA"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        return local.appendingPathComponent("D65", isDirectory: true)
    }()

    static var corrections: URL {
        base.appendingPathComponent("Corrections.json")
    }

    static var spectra: URL {
        base.appendingPathComponent("PrimarySpectra.json")
    }

    static var journal: URL {
        base.appendingPathComponent("TableJournal.json")
    }

    static var experiments: URL {
        base.appendingPathComponent("Experiments", isDirectory: true)
    }

    static var log: URL {
        base.appendingPathComponent("Logs", isDirectory: true).appendingPathComponent("d65.log")
    }
}
#endif
