import D65Calibration
import D65Core
import D65Desktop
import D65Display
import SwiftUI

/// Who should see D65, and the display spectra that make a non-1931 viewer possible.
private struct WhiteTargetSection: View {
    @ObservedObject var model: SessionModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("White target", selection: $model.viewer) {
                ForEach(Observer.allCases, id: \.self) { observer in
                    Text("D65 for \(observer.rawValue)").tag(observer)
                }
            }
            .fixedSize()
            spectraRow
            targetNote
        }
    }

    /// The display's primary spectra, if any, with the buttons that import or remove them.
    private var spectraRow: some View {
        HStack(spacing: 8) {
            if let spectra = model.spectra {
                Text("""
                Primary spectra: \(spectra.source) · \
                \(Int(spectra.range.lowerBound))–\(Int(spectra.range.upperBound)) nm
                """)
                Button("Remove") { model.removeSpectra() }.buttonStyle(.link)
            } else {
                Text("No primary spectra for this display")
            }
            Button("Import…") { pickFile() }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    /// The spectra import's error, or for a non-1931 viewer where the target lies on this display.
    @ViewBuilder private var targetNote: some View {
        if let error = model.spectraError {
            Text(error).font(.caption).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
        } else if model.viewer != .cie1931TwoDegree {
            if let target = model.whiteTarget {
                Text(String(
                    format: "On this display, D65 for %@ is x %.4f y %.4f to the iPhone’s CIE 1931 sensor, "
                        + "ΔE00 %.1f from standard D65.",
                    model.viewer.rawValue,
                    target.x,
                    target.y,
                    CalibrationEngine.whiteError(target.xyz()),
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("""
                Import the display’s primary spectra \
                (CSV of wavelength, red, green, blue from a spectroradiometer) to use this target.
                """)
                .font(.caption)
                .foregroundStyle(Theme.warn)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]
        panel.message = "Choose a CSV of wavelength, red, green, blue measured on full-drive primary patches."
        if panel.runModal() == .OK, let url = panel.url {
            model.importSpectra(from: url)
        }
    }
}

struct PrepareStep: View {
    @ObservedObject var model: SessionModel

    var body: some View {
        Text("Calibrate a display").font(.title2.weight(.semibold))
        Picker("Display", selection: $model.selectedID) {
            ForEach(model.displays) { display in
                Text("""
                \(display.name) — \(display.width) × \(display.height) · \
                \(Int(display.refreshRate.rounded())) Hz\(display.isBuiltin ? " · built-in" : "")
                """)
                .tag(Optional(display.id))
            }
        }
        .onChange(of: model.selectedID) { model.readMonitorSettings() }
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
            GridRow {
                Text("Monitor controls").foregroundStyle(.secondary)
                Text(model.flow.monitorSettingsText)
            }
            GridRow {
                Text("Takes").foregroundStyle(.secondary)
                Text("About 40 seconds")
            }
        }
        .font(.callout)
        .monospacedDigit()
        VStack(alignment: .leading, spacing: 8) {
            Guide("Dim the room. Strong ambient light makes the blue patch unmeasurable.")
            Guide(
                "Leave contrast and the picture preset as they are. "
                    + "D65 records them, and changing either later makes the correction stale.",
            )
            Guide(
                "You’ll press the iPhone face-down against the screen, inside an outline. "
                    + "Its own screen goes dark while it measures.",
            )
        }
        VStack(alignment: .leading, spacing: 6) {
            Picker("Colour difference", selection: $model.metric) {
                Text("CIEDE2000").tag(WhiteErrorMetric.ciede2000)
                Text("CAM16-UCS").tag(WhiteErrorMetric.cam16ucs)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            Text(model.flow.metricExplanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        WhiteTargetSection(model: model)
        Toggle("Measure only, without correcting", isOn: $model.measureOnly)
    }
}
