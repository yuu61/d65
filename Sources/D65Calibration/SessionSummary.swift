import D65Core
import Foundation

/// What a finished session means for the user: one sentence, a reason, and whether the result can be kept.
public struct SessionSummary: Sendable, Equatable {
    public enum Tone: String, Sendable {
        case success = "success"
        case partial = "partial"
        case info = "info"
        case warning = "warning"
        case critical = "critical"
    }

    /// The summary of one outcome, as the initialiser assigns it.
    private struct Parts {
        let tone: Tone
        let title: String
        let detail: String
        let suggestion: String?
        let canKeep: Bool
        let canRetry: Bool
    }

    public let tone: Tone
    public let title: String
    public let detail: String
    public let suggestion: String?
    /// The best measured pass improved on the baseline and passes the gate's ceiling.
    public let canKeep: Bool
    /// The phone can be placed again and the session retried without reconnecting.
    public let canRetry: Bool

    public init(record: ExperimentRecord) {
        let parts = Self.parts(for: record)
        tone = parts.tone
        title = parts.title
        detail = parts.detail
        suggestion = parts.suggestion
        canKeep = parts.canKeep
        canRetry = parts.canRetry
    }

    /// The verdict the probe shows. Only a kept-worthy result is reported as improved.
    public static func probeVerdict(for record: ExperimentRecord) -> CalibrationVerdict {
        if record.outcome == .confirmed {
            return .confirmed
        }
        return Self(record: record).canKeep ? .improved : .rejected
    }

    /// A failed restoration outweighs the outcome: it is all the summary reports.
    private static func parts(for record: ExperimentRecord) -> Parts {
        if !record.restorationErrors.isEmpty {
            return unrestored(record)
        }
        return switch record.outcome {
        case .converged:
            converged(record)

        case .stoppedImproving, .exhausted:
            levelledOff(record)

        case .confirmed:
            confirmed(record)

        case .rejected:
            rejected(record)

        case .measured:
            measured(record)

        case .cancelled:
            cancelled(record)

        case .failed:
            failed(record)
        }
    }

    private static func unrestored(_ record: ExperimentRecord) -> Parts {
        let display = record.display.name
        return Parts(
            tone: .critical,
            title: "D65 couldn’t confirm \(display) was restored",
            detail: record.restorationErrors.joined(separator: "\n"),
            suggestion: "Reset the display’s colours, then check the monitor’s own settings.",
            canKeep: false,
            canRetry: false,
        )
    }

    private static func converged(_ record: ExperimentRecord) -> Parts {
        let before = record.baselineDeltaE, best = record.bestDeltaE
        let improved = Self.improvement(in: record) != nil
        let unit = record.configuration.metric.label
        return Parts(
            tone: .success,
            title: "White is within tolerance",
            detail: "\(unit) to D65 went from \(fmt(before ?? .nan)) to \(fmt(best ?? .nan)), "
                + "measured in this session.",
            suggestion: nil,
            canKeep: improved,
            canRetry: true,
        )
    }

    private static func levelledOff(_ record: ExperimentRecord) -> Parts {
        let improvement = Self.improvement(in: record)
        let improved = improvement != nil
        let unit = record.configuration.metric.label
        return Parts(
            tone: improved ? .partial : .info,
            title: improved ? "Improved, then levelled off" : "No pass improved the white",
            detail: improvement.map { errors in
                "\(unit) went from \(fmt(errors.before)) to \(fmt(errors.best)). "
                    + "Further passes didn’t help, so the best pass is shown."
            } ?? "Every measured correction was no better than the original, so nothing is applied.",
            suggestion: improved ? nil : "Make sure the phone stays flat and still, then try again.",
            canKeep: improved,
            canRetry: true,
        )
    }

    private static func confirmed(_ record: ExperimentRecord) -> Parts {
        let before = record.baselineDeltaE
        let unit = record.configuration.metric.label
        let threshold = fmt(record.configuration.gate.minimumPreCorrectionDeltaE)
        return Parts(
            tone: .success,
            title: "Already within tolerance",
            detail: "White measured \(unit) \(fmt(before ?? .nan)) from D65, inside the \(threshold) threshold. "
                + "No correction is needed.",
            suggestion: nil,
            canKeep: false,
            canRetry: true,
        )
    }

    private static func rejected(_ record: ExperimentRecord) -> Parts {
        let display = record.display.name
        return Parts(
            tone: .info,
            title: "No correction passed the quality gate",
            detail: record.terminationReason.contains("luminance")
                ? ("Fixing this white would dim the screen by more than "
                    + "\(Int(record.configuration.gate.maximumLuminanceLoss * 100)) %. \(display) is unchanged.")
                : "No correction was predicted to help enough. \(display) is unchanged.",
            suggestion: "Try the monitor’s 6500 K or sRGB picture preset, then calibrate again.",
            canKeep: false,
            canRetry: true,
        )
    }

    private static func measured(_ record: ExperimentRecord) -> Parts {
        let before = record.baselineDeltaE
        let unit = record.configuration.metric.label
        return Parts(
            tone: .info,
            title: "Measurement complete",
            detail: before.map { "White measured \(unit) \(fmt($0)) from D65. Nothing was changed." }
                ?? "Nothing was changed.",
            suggestion: nil,
            canKeep: false,
            canRetry: true,
        )
    }

    private static func cancelled(_ record: ExperimentRecord) -> Parts {
        let display = record.display.name
        return Parts(
            tone: .info,
            title: "Cancelled",
            detail: "\(display) is back to its original white.",
            suggestion: nil,
            canKeep: false,
            canRetry: true,
        )
    }

    /// What went wrong, by the kind of failure; the record's reason for any other kind.
    private static func failed(_ record: ExperimentRecord) -> Parts {
        let display = record.display.name
        let phase = record.failedPhase ?? "a patch"
        let failureTone: Tone, failureTitle: String, failureDetail: String
        switch record.failure {
        case .noConsensus, .insufficientSamples:
            failureTone = .warning
            failureTitle = "Readings for \(phase) disagreed"
            failureDetail = "The phone probably moved during the patch. \(display) is back to its original white."

        case .invalidMeasurement:
            failureTone = .warning
            failureTitle = "The phone read almost no light"
            failureDetail = "Its top edge, where the sensor is, must sit inside the outline, "
                + "pressed flat against the screen."

        case .disconnected:
            failureTone = .warning
            failureTitle = "The iPhone disconnected during \(phase)"
            failureDetail = "Keep D65 Probe open and the phone on the same Wi-Fi. "
                + "\(display) is back to its original white."

        case .displayChanged:
            failureTone = .warning
            failureTitle = "\(display) changed mode during the session"
            failureDetail = "Leave resolution and refresh rate unchanged while measuring. The display was restored."

        default:
            failureTone = .warning
            failureTitle = "The session stopped"
            failureDetail = record.terminationReason
        }
        return Parts(
            tone: failureTone,
            title: failureTitle,
            detail: failureDetail,
            suggestion: nil,
            canKeep: false,
            canRetry: true,
        )
    }

    private static func fmt(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    /// The baseline and best error of a result worth keeping: a correction other than identity that
    /// beat the baseline and passes the gate's ceiling. Nil for every other session.
    private static func improvement(in record: ExperimentRecord) -> (before: Double, best: Double)? {
        guard
            let before = record.baselineDeltaE, let best = record.bestDeltaE,
            record.bestGains.map({ !$0.isIdentity }) == true,
            best < before, best <= record.configuration.gate.maximumPostCorrectionDeltaE
        else {
            return nil
        }
        return (before, best)
    }
}
