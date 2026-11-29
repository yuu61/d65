import D65Calibration
import D65Core
import D65Display
import D65Measurement
import Foundation

// Fakes shared by MetricAndObserverTests and ViewerObserverTests.

@MainActor
final class MetricClockPublic: CalibrationClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)

    func sleep(seconds: Double) async {
        now.addTimeInterval(seconds)
    }
}

@MainActor
final class MetricFakeDisplayPublic: CalibrationDisplay {
    let context = DisplayContext(identity: "d", name: "test", displayID: 1, width: 1, height: 1, refreshRate: 60)
    var begins = 0
    var applied: [RGBGains] = []

    func begin() {
        begins += 1
    }

    func validate() {
        // This display never changes, so it is always valid.
    }

    func setCumulativeGains(_ gains: RGBGains, gamma _: Double) {
        applied.append(gains)
    }

    func restore() {
        // The gains are only recorded, so there is no table to put back.
    }

    func readControl(_ code: UInt8) throws -> DDCValue {
        throw CalibrationError.controlUnavailable(code)
    }

    func writeControl(_ code: UInt8, value _: UInt16) throws {
        throw CalibrationError.controlUnavailable(code)
    }
}

@MainActor
final class MetricFakePresenterPublic: PatchPresenter {
    func show(_: CalibrationPatch) async {
        // No patch window in these tests.
    }

    func close() {
        // No patch window in these tests.
    }
}

@MainActor
final class MetricRecorderPublic: ExperimentRecorder {
    func save(_: ExperimentRecord) {
        // These tests read the record the engine returns; nothing is stored.
    }
}

let metricWhite = Chromaticity(x: 0.300, y: 0.315).xyz(luminance: 100)

@MainActor
final class MetricFakeProbePublic: CalibrationProbe {
    static let white = metricWhite

    let identity = ProbeIdentity(model: "test", build: "test")
    let verification: (Int) -> XYZ
    let observer: Observer
    var count = 0

    init(observer: Observer, verification: @escaping (Int) -> XYZ) {
        self.observer = observer
        self.verification = verification
    }

    func start(_: MeasurementRequest) {
        count += 1
    }

    func finish(_ request: MeasurementRequest) -> [TaggedMeasurement] {
        let xyz: XYZ = if count > 12 {
            verification(count - 13)
        } else if request.phase == "black" {
            .zero
        } else if request.phase.hasPrefix("grey"), let level = Double(request.phase.dropFirst(4)) {
            metricWhite.scaled(by: pow(level / 100, 2.2))
        } else {
            metricWhite
        }
        return (0 ..< 4).map { index in
            TaggedMeasurement(
                sessionID: request.sessionID,
                patchID: request.patchID,
                sample: MeasurementSample(xyz: xyz, lux: xyz.y),
                receivedAt: request.startedAt.addingTimeInterval(request.settlingSeconds + 0.1 + Double(index) * 0.4),
            )
        }
    }

    @discardableResult
    func stop() -> [TaggedMeasurement] {
        []
    }
}
