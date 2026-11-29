import D65Calibration
import D65Link
import D65Measurement
import Foundation

@MainActor
final class NetworkProbe: CalibrationProbe {
    let identity: ProbeIdentity
    var connected = true

    private let connection: any ProbeConnection
    private var request: MeasurementRequest?
    private var samples: [TaggedMeasurement] = []

    init(identity: ProbeIdentity, connection: any ProbeConnection) {
        self.identity = identity
        self.connection = connection
    }

    func start(_ request: MeasurementRequest) throws {
        guard connected else {
            throw CalibrationError.disconnected
        }
        self.request = request
        samples.removeAll()
        send(.measurementRequest(request))
    }

    func append(sessionID: UUID, patchID: UUID, sample: MeasurementSample) {
        guard
            connected, let request, request.sessionID == sessionID, request.patchID == patchID,
            samples.count < 256
        else {
            return
        }
        samples.append(TaggedMeasurement(sessionID: sessionID, patchID: patchID, sample: sample, receivedAt: Date()))
    }

    func finish(_ request: MeasurementRequest) throws -> [TaggedMeasurement] {
        guard connected else {
            throw CalibrationError.disconnected
        }
        guard self.request == request else {
            throw CalibrationError.invalidMeasurement
        }
        let result = samples
        stop()
        return result
    }

    @discardableResult
    func stop() -> [TaggedMeasurement] {
        let pending = samples
        if let request {
            send(.measurementEnd(sessionID: request.sessionID, patchID: request.patchID))
        }
        request = nil
        samples.removeAll()
        return pending
    }

    func sendFinal(_ message: CalibrationMessage) async {
        guard connected, let data = try? MessageFraming.encode(message) else {
            return
        }
        await withCheckedContinuation { continuation in
            connection.send(data) { continuation.resume() }
        }
    }

    func send(_ message: CalibrationMessage) {
        guard let data = try? MessageFraming.encode(message) else {
            return
        }
        connection.send(data, completion: nil)
    }
}
