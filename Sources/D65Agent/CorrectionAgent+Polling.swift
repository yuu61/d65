import Foundation

extension CorrectionAgent {
    private struct PollTarget: Sendable {
        let identity: String
        let displayID: UInt32
    }

    /// Blocking DDC reads, one display after another; runs off the main actor.
    nonisolated private static func read(
        _ targets: [PollTarget],
        from platform: any AgentPlatform,
    ) -> [String: MonitorReading] {
        var results: [String: MonitorReading] = [:]
        for target in targets {
            results[target.identity] = platform.monitorReading(displayID: target.displayID)
        }
        return results
    }

    /// Read guarded settings for displays whose correction records any. Skipped during a session
    /// (the engine owns the bus), for sleeping displays, and briefly after wake. The returned task
    /// finishes once the readings are in and the rows are refreshed.
    @discardableResult
    public func pollMonitorSettings() -> Task<Void, Never>? {
        guard calibrating == nil, clock.now >= pollPausedUntil else {
            return nil
        }
        // Plain loops and a static reader rather than closures over `results`: Swift 6.1's
        // ClosureLifetimeFixup pass crashes on the closure form of this function.
        var targets: [PollTarget] = []
        for row in rows {
            guard
                let correction = row.correction, !correction.guardedSettings.isEmpty,
                platform.isAwake(displayID: row.display.id)
            else {
                continue
            }
            targets.append(PollTarget(identity: row.display.identity, displayID: row.display.id))
        }
        guard !targets.isEmpty else {
            return nil
        }
        log(.debug, .ddc, "polling guarded settings on \(targets.count) display(s)")
        let agentPlatform = platform
        return Task.detached(priority: .utility) { [weak self] in
            let results = Self.read(targets, from: agentPlatform)
            await self?.apply(results)
        }
    }

    /// DDC endpoints may have been rebuilt during sleep: forget them, and hold polls until they answer.
    /// The returned task finishes after the first poll once they should.
    @discardableResult
    public func systemDidWake() -> Task<Void, Never> {
        log(
            .notice,
            .lifecycle,
            "system woke; DDC polls wait \(Int(Self.wakeQuietSeconds)) s, \(heldCount) correction(s) held",
        )
        controlGeneration = UUID()
        hardwareControls = [:]
        platform.refreshMonitorControl()
        pollPausedUntil = clock.now.addingTimeInterval(Self.wakeQuietSeconds)
        return Task {
            try? await clock.sleep(seconds: Self.wakeQuietSeconds + 1)
            hardwareControls = [:]
            controlGeneration = UUID()
            await pollMonitorSettings()?.value
        }
    }

    private func apply(_ results: [String: MonitorReading]) {
        readings.merge(results) { $1 }
        refresh()
    }
}
