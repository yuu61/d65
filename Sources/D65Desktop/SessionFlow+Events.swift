import D65Calibration
import D65Host
import Foundation

extension SessionFlow {
    func handle(_ event: SessionEvent) {
        SessionEventLog(logger: logger).log(event)
        switch event {
        case .listening, .listenerFailed, .probeConnected, .probeDisconnected, .probeRejected:
            handleConnection(event)

        case .placement, .startRequested, .cancelRequested:
            handlePatchWindow(event)

        case let .progress(progress):
            handle(progress)

        case let .finished(record, saveError):
            enterReview(record, saveError: saveError)

        case let .runFailed(text):
            keeper.finishCalibration()
            notice = text
            step = probe == nil ? .connect : .prepare
        }
    }

    /// The listener and the probe's connection; `handle` passes only those events.
    private func handleConnection(_ event: SessionEvent) {
        switch event {
        case .listening:
            break

        case let .listenerFailed(text):
            notice = text

        case let .probeConnected(identity):
            probe = identity
            notice = nil
            if step == .connect {
                enterPlacement()
            }

        case .probeDisconnected:
            probe = nil
            if step == .place {
                step = .connect
                waitingSince = Date()
            }
            if step == .connect {
                waitingSince = Date()
            }

        case let .probeRejected(text):
            notice = text

        default:
            break
        }
    }

    /// The placement and the keys pressed on the patch window; `handle` passes only those events.
    private func handlePatchWindow(_ event: SessionEvent) {
        switch event {
        case let .placement(reading):
            placement = reading
            if reading.state == .settled, autoStartArmed, step == .place {
                autoStartArmed = false
                startNow()
            }

        case .startRequested:
            if step == .place {
                startNow()
            }

        case .cancelRequested:
            if step == .place {
                step = .prepare
                onCue?(.bringToFront)
            }

        default:
            break
        }
    }

    private func handle(_ progress: CalibrationProgress) {
        switch progress {
        case let .patch(index, _, patch):
            patchIndex = index
            phase = patch.name
            onCue?(.announce("Measuring \(patch.name), \(index + 1) of \(patchCount)"))

        case .applying:
            patchIndex = patchCount

        case let .verifying(pass):
            verifyingPass = pass

        case let .passMeasured(pass):
            passes.append(pass)
            verifyingPass = nil

        case .restoring:
            break
        }
    }

    /// A run has ended: Review shows its record, and the result goes on the display only when it
    /// can be kept.
    private func enterReview(_ record: ExperimentRecord, saveError: String?) {
        self.record = record
        self.saveError = saveError
        let verdict = SessionSummary(record: record)
        summary = verdict
        if verdict.canKeep {
            keeper.preview(record)
        } else {
            keeper.finishCalibration()
        }
        step = .review
        onCue?(.bringToFront)
        onCue?(.announce(verdict.title))
    }
}
