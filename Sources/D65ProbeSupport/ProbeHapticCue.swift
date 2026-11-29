public enum ProbeHapticStrength: String, CaseIterable, Sendable {
    case off = "off"
    case subtle = "subtle"
    case clear = "clear"

    public var label: String {
        switch self {
        case .off:
            "Off"

        case .subtle:
            "Subtle"

        case .clear:
            "Clear"
        }
    }

    /// Maps a cue's relative weight (0.04–0.16) onto intensities a Taptic Engine actually renders:
    /// transients below about 0.25 are lost against a hand or a desk, which made the first tuning silent.
    func intensity(_ weight: Double) -> Double {
        switch self {
        case .off:
            0

        case .subtle:
            0.25 + 1.6 * weight

        case .clear:
            0.45 + 2.6 * weight
        }
    }
}

public struct ProbeHapticPlan: Sendable, Equatable {
    public struct Pulse: Sendable, Equatable {
        public let time: Double, intensity: Double, sharpness: Double
    }

    public let cue: ProbeHapticCue
    public let pulses: [Pulse]

    /// Conservative tail for transient playback, including the UIKit fallback.
    public var duration: Double {
        (pulses.last?.time ?? 0) + 0.08
    }
}

/// Discrete events, not a continuous distance/motion signal.
public enum ProbeHapticCue: Sendable, Hashable, CaseIterable {
    case connected, disconnected, placement
    case alignmentStarted, surfaceFound, surfaceLevel, alignmentNear, alignmentFinished, alignmentUnavailable
    case measurementStarted, verification
    case success, confirmed, measurementComplete, rejected, failure, refused, cancelled, selection

    /// One transient of a cue: its start in seconds, its relative weight and its relative sharpness.
    private struct Tap {
        let time: Double, weight: Double, sharpness: Double

        init(_ time: Double, _ weight: Double, _ sharpness: Double) {
            self.time = time
            self.weight = weight
            self.sharpness = sharpness
        }
    }

    public var isTerminal: Bool {
        switch self {
        case .success, .confirmed, .measurementComplete, .rejected, .failure, .refused, .cancelled:
            true

        default:
            false
        }
    }

    /// The taps of a connection cue.
    private var connectionTaps: [Tap] {
        switch self {
        case .connected:
            [Tap(0, 0.08, 0.2), Tap(0.075, 0.13, 0.25)]

        case .disconnected:
            [Tap(0, 0.13, 0.2), Tap(0.14, 0.08, 0.15)]

        case .placement:
            [Tap(0, 0.09, 0.2)]

        default:
            preconditionFailure("\(self) is not a connection cue")
        }
    }

    /// The taps of a depth-alignment cue.
    private var alignmentTaps: [Tap] {
        switch self {
        case .alignmentStarted:
            [Tap(0, 0.06, 0.15)]

        case .surfaceFound:
            [Tap(0, 0.065, 0.12)]

        case .surfaceLevel:
            [Tap(0, 0.07, 0.15), Tap(0.055, 0.09, 0.2)]

        case .alignmentNear:
            [Tap(0, 0.085, 0.2)]

        case .alignmentFinished:
            [Tap(0, 0.12, 0.25)]

        case .alignmentUnavailable:
            [Tap(0, 0.10, 0.12)]

        default:
            preconditionFailure("\(self) is not an alignment cue")
        }
    }

    /// The taps of a cue that opens a sampling window.
    private var measurementTaps: [Tap] {
        switch self {
        case .measurementStarted:
            [Tap(0, 0.12, 0.22), Tap(0.065, 0.14, 0.28)]

        case .verification:
            [Tap(0, 0.08, 0.20), Tap(0.055, 0.08, 0.20)]

        default:
            preconditionFailure("\(self) is not a measurement cue")
        }
    }

    /// The taps of a terminal cue.
    private var outcomeTaps: [Tap] {
        switch self {
        case .success:
            [Tap(0, 0.16, 0.3), Tap(0.11, 0.12, 0.22)]

        case .confirmed:
            [Tap(0, 0.11, 0.22), Tap(0.075, 0.11, 0.22)]

        case .measurementComplete:
            [Tap(0, 0.10, 0.16)]

        case .rejected, .refused:
            [Tap(0, 0.12, 0.18), Tap(0.15, 0.08, 0.12)]

        case .failure:
            [Tap(0, 0.14, 0.20), Tap(0.10, 0.10, 0.16), Tap(0.22, 0.08, 0.12)]

        case .cancelled:
            [Tap(0, 0.08, 0.12)]

        default:
            preconditionFailure("\(self) is not a terminal cue")
        }
    }

    public func plan(strength: ProbeHapticStrength) -> ProbeHapticPlan {
        let values: [Tap] = switch self {
        case .connected, .disconnected, .placement:
            connectionTaps

        case .alignmentStarted, .surfaceFound, .surfaceLevel, .alignmentNear, .alignmentFinished, .alignmentUnavailable:
            alignmentTaps

        case .measurementStarted, .verification:
            measurementTaps

        case .success, .confirmed, .measurementComplete, .rejected, .refused, .failure, .cancelled:
            outcomeTaps

        case .selection:
            [Tap(0, 0.055, 0.18)]
        }
        return ProbeHapticPlan(cue: self, pulses: values.map { tap in
            // A little sharpness keeps short taps crisp instead of a dull thud.
            .init(time: tap.time, intensity: strength.intensity(tap.weight), sharpness: 0.3 + 0.8 * tap.sharpness)
        })
    }
}
