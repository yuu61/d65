import D65Calibration
import D65Core
import D65Display

public extension SessionFlow {
    /// The display `selectedID` names, when it is online.
    var selected: DisplayInfo? {
        displays.first { $0.id == selectedID }
    }

    /// The white this session will steer to, or why it can't.
    var targetConfiguration: CalibrationConfiguration {
        var configuration = CalibrationConfiguration(mode: measureOnly ? .measureOnly : .calibrate)
        configuration.metric = metric
        if viewer != configuration.observer {
            configuration.viewerObserver = viewer
            configuration.primarySpectra = spectra
        }
        return configuration
    }

    /// The white the session will steer to, in the probe's observer. Nil when the chosen viewer
    /// can't be served: the display has no usable primary spectra.
    var whiteTarget: Chromaticity? {
        try? targetConfiguration.whiteTarget()
    }

    /// How many patches a session measures before any correction pass.
    var patchCount: Int {
        CalibrationPatch.sequence.count
    }

    /// A rough estimate of the seconds left in Measure: the patches still to come, plus two more
    /// measurements when correcting.
    var secondsRemaining: Int {
        let config = CalibrationConfiguration(mode: .calibrate)
        let per = config.settlingSeconds + config.samplingSeconds
        return Int((Double(patchCount - patchIndex) * per + (measureOnly ? 0 : 2 * per)).rounded())
    }
}
