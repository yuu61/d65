import D65Calibration
import Foundation

public extension CorrectionAgent {
    /// The engine must capture the display's original table, so any held correction steps aside,
    /// and the hardware controls finish what they are doing and stay off the bus.
    func prepareForCalibration(identity: String) async {
        calibrating = identity
        controlsPaused = true
        controlGeneration = UUID()
        // Await the worker so an already-running adjustment finishes before patch measurement.
        await platform.setAdjustmentsSuspended(true)
        guard calibrating == identity, !Task.isCancelled else {
            return
        }
        if holds[identity] != nil {
            log(.info, .correction, "released the correction on \(name(of: identity)) for calibration")
        }
        try? holds[identity]?.hold.release()
        holds[identity] = nil
        refresh()
    }

    /// Put a session's best result on the display while the user reviews it.
    func preview(_ record: ExperimentRecord) {
        guard
            let gains = record.bestGains,
            let display = rows.first(where: { $0.id == record.display.identity })?.display
        else {
            return
        }
        do { try hold(for: display).preview(gains, gamma: record.gamma) } catch { setError(
            "Couldn’t preview the correction: \(error)",
            for: display.identity,
        ) }
        refresh()
    }

    /// Store a session's best result and keep holding it.
    func keep(_ record: ExperimentRecord) {
        guard let gains = record.bestGains else {
            return
        }
        do {
            try store.save(StoredCorrection(record: record, gains: gains))
            holds[record.display.identity]?.hold.keep()
            userPaused.remove(record.display.identity)
            log(.notice, .correction, """
            kept correction for \(record.display.name) from session \(record.id.uuidString): \
            gains \(Self.describe(gains))
            """)
        } catch { setError("Couldn’t save the correction: \(error)", for: record.display.identity) }
        finishCalibration()
    }

    /// Drop any preview and return the display to its stored correction, if it has one. The returned
    /// task finishes once the hardware controls are back, unless another session started first.
    @discardableResult
    func finishCalibration() -> Task<Void, Never> {
        if let identity = calibrating, holds[identity]?.hold.state == .previewing {
            try? holds[identity]?.hold.release()
            holds[identity] = nil
        }
        calibrating = nil
        hardwareControls = [:]
        controlGeneration = UUID()
        let resume = Task {
            guard calibrating == nil else {
                return
            }
            await platform.setAdjustmentsSuspended(false)
            guard calibrating == nil else {
                return
            }
            controlsPaused = false
            controlGeneration = UUID()
        }
        readings.removeAll()
        refresh()
        pollMonitorSettings()
        return resume
    }

    /// Restore every held display, e.g. before quitting. Returns how many could not be restored.
    @discardableResult
    func releaseAll() -> Int {
        var failures = 0
        for (identity, entry) in holds {
            do { try entry.hold.release() } catch {
                failures += 1
                log(.error, .correction, "couldn’t restore \(name(of: identity)): \(String(describing: error))")
            }
        }
        holds.removeAll()
        return failures
    }
}
