import D65Core
import Foundation

/// Imported primary spectra, one set per display identity (versioned JSON). A display's spectra
/// depend on its panel, not its mode, so they are keyed by identity alone.
@MainActor
public final class PrimarySpectraStore {
    private struct File: Codable {
        var schemaVersion = 1
        var spectra: [String: PrimarySpectra]
    }

    /// The JSON file the store loads when it is created and rewrites on every change.
    public let url: URL
    /// Every imported set, keyed by display identity.
    public private(set) var spectra: [String: PrimarySpectra] = [:]

    /// Load the store at `url`. A file that is missing, unreadable or of another schema version
    /// gives an empty store.
    public init(url: URL) {
        self.url = url
        if
            let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(File.self, from: data),
            file.schemaVersion == 1
        {
            spectra = file.spectra
        }
    }

    /// The spectra imported for this display, or nil when none were.
    public func spectra(for displayIdentity: String) -> PrimarySpectra? {
        spectra[displayIdentity]
    }

    /// Set this display's spectra, replacing any it had, and write the file.
    public func save(_ value: PrimarySpectra, for displayIdentity: String) throws {
        spectra[displayIdentity] = value
        try write()
    }

    /// Forget this display's spectra and write the file.
    public func remove(for displayIdentity: String) throws {
        spectra[displayIdentity] = nil
        try write()
    }

    private func write() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(File(spectra: spectra)).write(to: url, options: .atomic)
    }
}
