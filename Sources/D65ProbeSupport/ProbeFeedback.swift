import D65Measurement
import Foundation

/// Testable haptic timing/measurement policy. Times are monotonic seconds supplied by the adapter.
public struct ProbeFeedbackPolicy: Sendable {
    public var strength: ProbeHapticStrength
    public private(set) var active = true
    public private(set) var playbackInFlight = false

    private var quietUntil = -Double.infinity
    private var lastCueTime = -Double.infinity
    private var cueTimes: [ProbeHapticCue: Double] = [:]
    private var window: UUID?
    private var seenWindows: Set<UUID> = []
    private var terminalSent = false
    private var connectivityAlerted = false
    private var alignmentActive = false
    private var reliableSince: Double?
    private var levelSince: Double?
    private var nearSince: Double?
    private var missingSince: Double?
    private var alignmentCues: Set<ProbeHapticCue> = []

    public init(strength: ProbeHapticStrength = .subtle) {
        self.strength = strength
    }

    public mutating func setActive(_ value: Bool) {
        active = value
    }

    public mutating func beginPlacement() {
        window = nil
        seenWindows.removeAll()
        terminalSent = false
        connectivityAlerted = false
    }

    public mutating func playbackBegan() {
        playbackInFlight = true
    }

    public mutating func playbackEnded(at now: Double) {
        guard playbackInFlight else {
            return
        }
        playbackInFlight = false
        quietUntil = max(quietUntil, now + 0.25)
    }

    public func permitsColourSample(at now: Double) -> Bool {
        active && !playbackInFlight && now >= quietUntil
    }

    public mutating func request(_ cue: ProbeHapticCue, at now: Double) -> ProbeHapticPlan? {
        guard window == nil else {
            return nil
        } // No delayed cues may leak into a sample window.
        return decide(cue, at: now)
    }

    public mutating func openWindow(
        id: UUID,
        first: Bool,
        verification: Bool,
        settlingSeconds: Double,
        at now: Double,
    ) -> ProbeHapticPlan? {
        guard seenWindows.insert(id).inserted else {
            return nil
        }
        window = id
        // Ordinary patches stay silent: the user can't act on them, and each tap nudges a phone
        // lying on the glass. Only the start and each verification pass are felt.
        guard first || verification else {
            return nil
        }
        let cue: ProbeHapticCue = first ? .measurementStarted : .verification
        let duration = cue.plan(strength: strength).duration
        guard settlingSeconds.isFinite, settlingSeconds >= duration + 0.25 + 0.05 else {
            return nil
        }
        return decide(cue, at: now)
    }

    public mutating func closeWindow(id: UUID) {
        if window == id {
            window = nil
        }
    }

    public mutating func endWindows() {
        window = nil
    }

    public mutating func alignment(_ reading: DepthAlignmentReading, at now: Double) -> ProbeHapticPlan? {
        guard window == nil else {
            return nil
        }
        if reading.status == .starting {
            return beginAlignment(at: now)
        }
        if reading.status == .finished || reading.status == .unavailable {
            return endAlignment(reading.status, at: now)
        }
        guard alignmentActive, active, strength != .off, !playbackInFlight, now >= quietUntil else {
            return nil
        }
        if
            reading.status == .estimate, let distance = reading.distanceMeters, let tilt = reading.tiltDegrees,
            distance.isFinite, tilt.isFinite, distance >= 0.20, distance <= 1.5, (0 ... 65).contains(tilt)
        {
            return surfaceEstimated(distance: distance, tilt: tilt, at: now)
        }
        if reading.status == .noReliableDepth {
            return depthMissing(at: now)
        }
        return nil
    }

    /// A new alignment episode: every milestone and timer starts again.
    private mutating func beginAlignment(at now: Double) -> ProbeHapticPlan? {
        guard !alignmentActive else {
            return nil
        }
        alignmentActive = true
        alignmentCues.removeAll()
        reliableSince = nil
        levelSince = nil
        nearSince = nil
        missingSince = nil
        return request(.alignmentStarted, at: now)
    }

    /// The camera has finished or become unavailable: the episode ends with the matching cue.
    private mutating func endAlignment(
        _ status: DepthAlignmentReading.Status,
        at now: Double,
    ) -> ProbeHapticPlan? {
        guard alignmentActive else {
            return nil
        }
        alignmentActive = false
        return request(status == .finished ? .alignmentFinished : .alignmentUnavailable, at: now)
    }

    /// A usable surface estimate: track how long the surface has been found, level and near, and
    /// play the first milestone held long enough that hasn't been played this episode.
    private mutating func surfaceEstimated(distance: Double, tilt: Double, at now: Double) -> ProbeHapticPlan? {
        missingSince = nil
        reliableSince = reliableSince ?? now
        if tilt <= 3 {
            levelSince = levelSince ?? now
        } else if tilt >= 6 {
            levelSince = nil
        }
        if distance <= 0.30 {
            nearSince = nearSince ?? now
        } else if distance >= 0.35 {
            nearSince = nil
        }
        let cue = milestone(at: now)
        if let cue, let plan = request(cue, at: now) {
            alignmentCues.insert(cue)
            // A stronger milestone also conveys that a surface was found.
            if cue == .surfaceLevel || cue == .alignmentNear {
                alignmentCues.insert(.surfaceFound)
            }
            return plan
        }
        return nil
    }

    /// The milestone due now, strongest first: level, then near, then found.
    private func milestone(at now: Double) -> ProbeHapticCue? {
        if
            let levelSince, now - levelSince >= 0.6,
            !alignmentCues.contains(.surfaceLevel)
        {
            .surfaceLevel
        } else if let nearSince, now - nearSince >= 0.6, !alignmentCues.contains(.alignmentNear) {
            .alignmentNear
        } else if
            let reliableSince, now - reliableSince >= 0.6,
            !alignmentCues.contains(.surfaceFound)
        {
            .surfaceFound
        } else {
            nil
        }
    }

    /// No reliable depth: the surface timers stop, and after a second without depth the
    /// unavailable cue plays once.
    private mutating func depthMissing(at now: Double) -> ProbeHapticPlan? {
        reliableSince = nil
        levelSince = nil
        nearSince = nil
        missingSince = missingSince ?? now
        if
            let missingSince, now - missingSince >= 1, !alignmentCues.contains(.alignmentUnavailable),
            let plan = request(.alignmentUnavailable, at: now)
        {
            alignmentCues.insert(.alignmentUnavailable)
            return plan
        }
        return nil
    }

    private mutating func decide(_ cue: ProbeHapticCue, at now: Double) -> ProbeHapticPlan? {
        guard active, strength != .off, now.isFinite, !playbackInFlight else {
            return nil
        }
        if connectivityAlerted, cue == .connected || cue == .disconnected || cue == .refused {
            return nil
        }
        // Even a deduplicated terminal refusal starts a quiet reconnect episode.
        if cue == .disconnected || cue == .refused {
            connectivityAlerted = true
        }
        if cue.isTerminal, terminalSent {
            return nil
        }
        guard
            now - (cueTimes[cue] ?? -.infinity) >= 1.5,
            cue.isTerminal || now - lastCueTime >= 0.35
        else {
            return nil
        }
        if cue.isTerminal {
            terminalSent = true
        }
        cueTimes[cue] = now
        lastCueTime = now
        return cue.plan(strength: strength)
    }
}
