import D65Core
import D65Link
import D65ProbeSupport

/// How the probe follows the Mac's session: link events move the phase and cue the haptics, and the
/// depth camera goes off once placement is over or the link drops.
extension ProbeModel {
    func handle(_ event: LinkEvent) {
        switch event {
        case .searching, .browseFailed, .connected, .disconnected:
            handleConnection(event)

        case .placementStarted, .placementEnded, .measuring, .sampleWindowOpened, .sampleWindowClosed:
            handleSampling(event)

        case .result, .sessionEnded:
            handleSessionEnd(event)

        case let .failure(code, message):
            handleFailure(code: code, message: message)
        }
    }

    private func handleConnection(_ event: LinkEvent) {
        switch event {
        case .searching:
            if !isTerminal {
                phase = .searching
            }

        case let .browseFailed(text):
            if phase != .localNetworkOff(text) {
                haptics.play(.refused)
            }
            phase = .localNetworkOff(text)

        case .connected:
            phase = .ready
            haptics.connectionOpened()

        case .disconnected:
            alignment.stop()
            haptics.connectionClosed()
            phase = .searching

        default:
            // handle(_:) sends every other event to another handler.
            break
        }
    }

    private func handleSampling(_ event: LinkEvent) {
        switch event {
        case .placementStarted:
            phase = .placing
            haptics.placementStarted()
            if let alignmentReading {
                link.sendAlignment(alignmentReading)
            }

        case .placementEnded:
            alignment.stop()
            if phase == .placing {
                phase = .ready
            }

        case let .measuring(name, fraction):
            alignment.stop()
            haptics.progress(name)
            phase = .measuring(phase: name, fraction: fraction)

        case let .sampleWindowOpened(request):
            haptics.windowOpened(request)

        case let .sampleWindowClosed(request):
            haptics.windowClosed(request)

        default:
            // handle(_:) sends every other event to another handler.
            break
        }
    }

    private func handleSessionEnd(_ event: LinkEvent) {
        switch event {
        case let .result(verdict, before, after):
            phase = .result(verdict: verdict, before: before, after: after)
            haptics.completed(verdict == .rejected ? .rejected : (verdict == .confirmed ? .confirmed : .success))

        case .sessionEnded:
            haptics.sessionEnded()
            alignment.stop()
            if case .measuring = phase {
                phase = .ready
            }
            if phase == .placing {
                phase = .ready
            }

        default:
            // handle(_:) sends every other event to another handler.
            break
        }
    }

    private func handleFailure(code: Int, message: String) {
        alignment.stop()
        switch LinkFailure(rawValue: code) {
        case .cancelled:
            phase = .cancelled
            haptics.completed(.cancelled)

        case .measurementComplete:
            phase = .measurementComplete
            haptics.completed(.measurementComplete)

        case .busy, .incompatible:
            phase = .refused(message)
            haptics.completed(.refused)

        default:
            phase = .failed(message)
            haptics.completed(.failure)
        }
    }
}
