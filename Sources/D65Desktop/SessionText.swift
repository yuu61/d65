import D65Calibration
import D65Core
import D65Display
import Foundation

/// The session window's words that follow from the flow's state, the same on every desktop app.
public extension SessionFlow {
    /// What the placement is doing, under its progress bar.
    var placementText: String {
        if placement.alignment?.blocksColourSampling == true {
            return "Waiting for depth alignment to finish"
        }
        switch placement.state {
        case .waiting:
            return "Waiting for the first reading"

        case .tooDark:
            return "Too dark — the sensor, at the top edge, must sit inside the outline"

        case .moving:
            return "Hold the phone still"

        case .settling:
            return String(format: "Steady for %.1f of 1.5 s", placement.steadyFraction * 1.5)

        case .settled:
            return "Steady — starting"
        }
    }

    /// The Measure step's heading: which patch is being measured, or that the correction is under way.
    var measureTitle: String {
        if let pass = verifyingPass {
            return "Correcting · pass \(pass) of up to 3"
        }
        if patchIndex >= patchCount {
            return "Correcting"
        }
        return "Measuring · \(patchIndex + 1) of \(patchCount) · \(phase)"
    }

    /// Under the Measure step's progress: the time left while patches are measured, then what the
    /// correction passes are doing.
    var measureFootnote: String {
        patchIndex < patchCount
            ? "About \(secondsRemaining) s left. Keep the phone still; readings taken while it moves are discarded."
            : "Applying the correction and measuring white again."
    }

    /// The selected display's guarded monitor settings, as Prepare lists them.
    var monitorSettingsText: String {
        guard !monitorSettings.isEmpty
        else {
            return "Not readable over DDC — D65 can’t warn if contrast changes later"
        }
        return MCCS.guardedSettings
            .compactMap { setting in
                monitorSettings[setting.name].map { value in
                    setting.code == MCCS.colorPreset
                        ? "preset \(MCCS.presetName(value) ?? String(value))"
                        : "\(MCCS.name(of: setting.code).lowercased()) \(value)"
                }
            }
            .joined(separator: ", ")
    }

    /// What the chosen colour-difference metric does in a session, under its picker in Prepare.
    var metricExplanation: String {
        metric == .ciede2000
            ? "Scores the white against D65 for the quality gate and the stopping rule. Review shows both metrics."
            : ("CAM16-UCS, viewed adapted to D65. The gate keeps its thresholds, which were chosen on CIEDE2000; "
                + "Review shows both metrics.")
    }

    /// The selected display's imported primary spectra, by source and wavelength range, or that it
    /// has none.
    var spectraText: String {
        guard let spectra else {
            return "No primary spectra for this display"
        }
        let range = "\(Int(spectra.range.lowerBound))–\(Int(spectra.range.upperBound))"
        return "Primary spectra: \(spectra.source) · \(range) nm"
    }

    /// Why the chosen white target can or can't be used; nil for the probe's own observer.
    var whiteTargetExplanation: (text: String, isWarning: Bool)? {
        if let spectraError {
            return (spectraError, true)
        }
        guard viewer != .cie1931TwoDegree else {
            return nil
        }
        guard let target = whiteTarget else {
            return (
                "Import the display’s primary spectra (CSV of wavelength, red, green, blue from a "
                    + "spectroradiometer) to use this target.",
                true,
            )
        }
        // No %@: String(format:) takes Swift strings only where Foundation bridges to Objective-C.
        return (
            "On this display, D65 for \(viewer.rawValue) is "
                + String(
                    format: "x %.4f y %.4f to the iPhone’s CIE 1931 sensor, ΔE00 %.1f from standard D65.",
                    target.x,
                    target.y,
                    CalibrationEngine.whiteError(target.xyz()),
                ),
            false,
        )
    }

    /// The result's explanation; a result that can be kept is already on the display.
    var reviewDetail: String? {
        guard let summary else {
            return nil
        }
        guard summary.canKeep, let record else {
            return summary.detail
        }
        return "Now showing on \(record.display.name). " + summary.detail
    }
}
