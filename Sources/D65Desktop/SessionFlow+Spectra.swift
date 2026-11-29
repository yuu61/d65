import D65Core
import Foundation

public extension SessionFlow {
    /// The selected display's imported primary spectra, if it has any.
    var spectra: PrimarySpectra? {
        _ = spectraRevision
        guard let selected else {
            return nil
        }
        return spectraStore.spectra(for: selected.identity)
    }

    /// Import the selected display's primary spectra from a CSV file and store them. A file that
    /// can't be read or used sets `spectraError` instead.
    func importSpectra(from url: URL) {
        guard let display = selected else {
            return
        }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let imported = try PrimarySpectra(csv: text, source: url.lastPathComponent)
            _ = try ObserverTransform.primaryMatrix(imported, observer: .cie1931TwoDegree)
            try spectraStore.save(imported, for: display.identity)
            spectraError = nil
            logger.log(.notice, .store, "imported primary spectra for \(display.name)")
        } catch let error as PrimarySpectra.ImportError {
            spectraError = error.description
        } catch is ObserverTransform.TransformError {
            spectraError = "The three primaries are too similar to tell apart; check the file's columns."
        } catch {
            spectraError = "Couldn’t read \(url.lastPathComponent): \(error.localizedDescription)"
        }
        if let spectraError {
            logger.log(.error, .store, "primary spectra import failed: \(spectraError)")
        }
        spectraRevision += 1
    }

    /// Forget the selected display's primary spectra.
    func removeSpectra() {
        guard let display = selected else {
            return
        }
        try? spectraStore.remove(for: display.identity)
        spectraRevision += 1
    }
}
