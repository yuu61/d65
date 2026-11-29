import D65Calibration
import D65Core
import D65Display
import D65Measurement
import Foundation

// The engine's surroundings for CalibrationEngineTests and its extensions.

@MainActor
final class Fixture {
    static let white = Chromaticity(x: 0.300, y: 0.315).xyz(luminance: 100)

    let engine = CalibrationEngine()
    let display = FakeDisplay()
    let probe = FakeProbe()
    let presenter = FakePresenter()
    let recorder = MemoryRecorder()

    func run(_ mode: CalibrationMode) async throws -> ExperimentRecord {
        try await run(.init(mode: mode))
    }

    func run(_ configuration: CalibrationConfiguration) async throws -> ExperimentRecord {
        try await engine.run(
            configuration: configuration,
            boundaries: .init(
                display: display,
                probe: probe,
                presenter: presenter,
                clock: ImmediateClock(),
            ),
            recorder: recorder,
            softwareRevision: "test-revision",
        )
    }
}

@MainActor
class ImmediateClock: CalibrationClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)

    func sleep(seconds: Double) async {
        now.addTimeInterval(seconds)
    }
}

@MainActor
final class FakeProbe: CalibrationProbe {
    let identity = ProbeIdentity(model: "test-probe", build: "test-os")
    var request: MeasurementRequest?
    var count = 0
    var missingAt: Int?
    var disconnectAt: Int?
    var verification: ((Int) -> XYZ)?
    var initialWhite = Fixture.white

    func start(_ request: MeasurementRequest) {
        self.request = request
        count += 1
    }

    func finish(_ request: MeasurementRequest) throws -> [TaggedMeasurement] {
        if count == disconnectAt {
            throw CalibrationError.disconnected
        }
        if count == missingAt {
            return []
        }
        let xyz: XYZ = if count > 12 {
            verification?(count - 13) ?? Fixture.white
        } else if request.phase == "black" {
            .zero
        } else if request.phase.hasPrefix("grey"), let level = Double(request.phase.dropFirst(4)) {
            initialWhite.scaled(by: pow(level / 100, 2.2))
        } else {
            initialWhite
        }
        return (0 ..< 4).map { index in
            TaggedMeasurement(
                sessionID: request.sessionID,
                patchID: request.patchID,
                sample: MeasurementSample(xyz: xyz, lux: xyz.y),
                receivedAt: request.startedAt
                    .addingTimeInterval(request.settlingSeconds + 0.1 + Double(index) * 0.4),
            )
        }
    }

    @discardableResult
    func stop() -> [TaggedMeasurement] {
        request = nil
        return []
    }
}

@MainActor
final class FakePresenter: PatchPresenter {
    var closed = false

    func show(_: CalibrationPatch) async {
        closed = false
    }

    func close() {
        closed = true
    }
}

@MainActor
final class MemoryRecorder: ExperimentRecorder {
    var records: [ExperimentRecord] = []
    var fail = false

    func save(_ record: ExperimentRecord) throws {
        if fail {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        records.append(record)
    }
}

@MainActor
final class FakeDisplay: CalibrationDisplay {
    let context = DisplayContext(
        identity: "display-1",
        name: "test",
        displayID: 1,
        width: 1_920,
        height: 1_080,
        refreshRate: 60,
        monitorSettings: ["contrast": 50],
    )
    var table = [0.1, 0.4, 0.8]
    var baseline: [Double] = []
    var applied: [RGBGains] = []
    var begins = 0, restores = 0, validations = 0
    var failApply = false, failRestore = false, failNextWrite = false
    var failValidationAt: Int?
    var controls: [UInt8: UInt16] = [0x10: 30, 0x12: 50, 0x16: 49, 0x6C: 50]
    var writes: [(UInt8, UInt16)] = []

    func begin() {
        baseline = table
        begins += 1
    }

    func validate() throws {
        validations += 1
        if validations == failValidationAt {
            throw CalibrationError.displayChanged
        }
    }

    func setCumulativeGains(_ gains: RGBGains, gamma: Double) throws {
        applied.append(gains)
        table = GammaTable.scaledLinear(baseline, by: gains.b, gamma: gamma)
        if failApply {
            throw CalibrationError.invalidConfiguration
        }
    }

    func restore() throws {
        restores += 1
        if failRestore {
            throw CalibrationError.displayChanged
        }
        table = baseline
    }

    func readControl(_ code: UInt8) throws -> DDCValue {
        guard let value = controls[code] else {
            throw CalibrationError.controlUnavailable(code)
        }
        return DDCValue(current: value, maximum: 100)
    }

    func writeControl(_ code: UInt8, value: UInt16) throws {
        writes.append((code, value))
        controls[code] = value
        if failNextWrite {
            failNextWrite = false
            throw CalibrationError.writeFailed(code)
        }
    }
}
