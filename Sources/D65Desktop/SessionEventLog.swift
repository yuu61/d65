import D65Agent
import D65Calibration
import D65Host
import Foundation

/// One log line per session event, at the level its consequence deserves.
struct SessionEventLog {
    let logger: any AgentLog

    func log(_ event: SessionEvent) {
        switch event {
        case .listening, .listenerFailed, .probeConnected, .probeDisconnected, .probeRejected:
            logConnection(event)

        case .placement, .startRequested, .cancelRequested:
            logPatchWindow(event)

        case let .progress(progress):
            log(progress)

        case let .finished(record, saveError):
            logFinished(record, saveError: saveError)

        case let .runFailed(text):
            logger.log(.error, .session, "run failed to start: \(text)")
        }
    }

    /// The listener and the probe's connection; `log` passes only those events.
    private func logConnection(_ event: SessionEvent) {
        switch event {
        case .listening:
            logger.log(.notice, .network, "listening on port 50515, advertising _d65._tcp")

        case let .listenerFailed(text):
            logger.log(.error, .network, "listener failed: \(text)")

        case let .probeConnected(identity):
            logger.log(.notice, .network, "probe connected: \(identity.model), build \(identity.build)")

        case .probeDisconnected:
            logger.log(.notice, .network, "probe disconnected")

        case let .probeRejected(text):
            logger.log(.notice, .network, "probe refused: \(text)")

        default:
            break
        }
    }

    /// The placement and the keys pressed on the patch window; `log` passes only those events.
    private func logPatchWindow(_ event: SessionEvent) {
        switch event {
        case let .placement(reading):
            logger.log(.debug, .session, "placement \(reading.state.rawValue)")

        case .startRequested:
            logger.log(.info, .session, "start requested on the patch window")

        case .cancelRequested:
            logger.log(.info, .session, "cancel requested on the patch window")

        default:
            break
        }
    }

    private func log(_ progress: CalibrationProgress) {
        switch progress {
        case let .patch(index, total, patch):
            logger.log(.debug, .session, "patch \(index + 1)/\(total): \(patch.name)")

        case let .applying(pass, gains):
            logger.log(.info, .session, "applying pass \(pass): R \(gains.r) G \(gains.g) B \(gains.b)")

        case let .verifying(pass):
            logger.log(.debug, .session, "verifying pass \(pass)")

        case let .passMeasured(pass):
            logger.log(.info, .session, "pass \(pass.number) measured: ΔE \(String(format: "%.3f", pass.deltaE))")

        case .restoring:
            logger.log(.info, .session, "restoring the display")
        }
    }

    private func logFinished(_ record: ExperimentRecord, saveError: String?) {
        let baseline = record.baselineDeltaE.map { String(format: "%.3f", $0) } ?? "–"
        let best = record.bestDeltaE.map { String(format: "%.3f", $0) } ?? "–"
        logger.log(.notice, .session, """
        session \(record.id.uuidString) on \(record.display.name) \
        \(record.outcome.rawValue): ΔE \(baseline) → \(best), \
        \(record.passes.count) pass(es); \(record.terminationReason)
        """)
        for failure in record.restorationErrors {
            logger.log(.fault, .session, "display not restored after session: \(failure)")
        }
        if let saveError {
            logger.log(.error, .store, "couldn’t save the session record: \(saveError)")
        }
    }
}
