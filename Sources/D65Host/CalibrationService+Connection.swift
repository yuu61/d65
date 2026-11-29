import D65Calibration
import D65Link
import Foundation

extension CalibrationService {
    func accept(_ candidate: any ProbeConnection) {
        guard lease.claim(ObjectIdentifier(candidate)) else {
            refuse(candidate, code: .busy, message: "This Mac is already measuring with another iPhone.")
            return
        }
        connection = candidate
        buffer.removeAll()
        candidate.start(onData: { [weak self, weak candidate] data in
            guard let self, let candidate else {
                return
            }
            receive(data, from: candidate)
        }, onClose: { [weak self, weak candidate] in
            guard let self, let candidate else {
                return
            }
            disconnect(candidate)
        })
        // Do not let a silent TCP connection reserve the sensor slot forever.
        Task { @MainActor [weak self, weak candidate] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, let candidate, connection === candidate, probe == nil else {
                return
            }
            disconnect(candidate)
        }
    }

    /// The lease is held until restoration completes, even when the TCP connection has gone.
    func releaseProbe(_ candidate: any ProbeConnection) {
        probe = nil
        probeIdentity = nil
        lease.release(ObjectIdentifier(candidate))
    }

    /// Tell the phone why before closing, so it never just sees a dropped connection.
    private func refuse(_ candidate: any ProbeConnection, code: LinkFailure, message: String) {
        onEvent?(.probeRejected(message))
        candidate.start(
            onData: { _ in
                // A refused probe is not listened to.
            },
            onClose: {
                // It never held the lease, so there is nothing to release.
            },
        )
        if let data = try? MessageFraming.encode(.failure(code: code.rawValue, message: message)) {
            candidate.send(data) { candidate.cancel() }
        } else {
            candidate.cancel()
        }
        Task {
            try? await Task.sleep(for: .seconds(3))
            candidate.cancel()
        }
    }

    private func receive(_ data: Data, from candidate: any ProbeConnection) {
        guard connection === candidate else {
            return
        }
        buffer.append(data)
        do {
            let messages = try MessageFraming.drain(&buffer)
            for message in messages {
                handle(message, from: candidate)
            }
        } catch {
            disconnect(candidate)
        }
    }

    private func disconnect(_ candidate: any ProbeConnection) {
        guard connection === candidate else {
            return
        }
        let hadProbe = probe != nil
        endPlacement()
        candidate.cancel()
        probe?.connected = false
        task?.cancel()
        connection = nil
        buffer.removeAll()
        if task == nil {
            releaseProbe(candidate)
        }
        if hadProbe {
            onEvent?(.probeDisconnected)
        }
    }

    private func handle(_ message: CalibrationMessage, from candidate: any ProbeConnection) {
        switch message {
        case let .helloV2(model, build, version):
            answerHello(model: model, build: build, version: version, from: candidate)

        case let .taggedSample(sessionID, patchID, sample):
            probe?.append(sessionID: sessionID, patchID: patchID, sample: sample)

        case let .previewSample(sessionID, sample, stable):
            guard sessionID == placementID else {
                return
            }
            report(placement.add(sample, stable: stable && !alignment.blocksColourSampling, at: Date()))

        case let .depthAlignment(sessionID, reading):
            guard sessionID == placementID, task == nil else {
                return
            }
            alignment.receive(reading, at: Date())
            if reading.blocksColourSampling {
                placement = PlacementMonitor()
            }
            report(placement.tick(at: Date()))

        case .hello:
            let text = "D65 Probe is out of date (protocol 1). Rebuild it for protocol \(Link.protocolVersion)."
            onEvent?(.probeRejected(text))
            disconnect(candidate)

        default:
            break
        }
    }

    /// A probe's handshake: it holds the connection from now on, unless one already does or it
    /// speaks another protocol version, which it is told before the connection closes.
    private func answerHello(model: String, build: String, version: Int, from candidate: any ProbeConnection) {
        guard probe == nil else {
            return
        }
        guard version == Link.protocolVersion else {
            let text = "D65 Probe speaks protocol \(version); this Mac needs \(Link.protocolVersion). "
                + "Rebuild the probe."
            onEvent?(.probeRejected(text))
            if let data = try? MessageFraming.encode(.failure(
                code: LinkFailure.incompatible.rawValue,
                message: text,
            )) {
                candidate.send(data) { [weak self] in self?.disconnect(candidate) }
            } else {
                disconnect(candidate)
            }
            return
        }
        let identity = ProbeIdentity(model: model, build: build)
        probe = NetworkProbe(identity: identity, connection: candidate)
        probeIdentity = identity
        onEvent?(.probeConnected(identity))
    }
}
