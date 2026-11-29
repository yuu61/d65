import D65Calibration
import D65Core
import D65Measurement
import XCTest

@MainActor
final class PlacementMonitorTests: XCTestCase {
    func testSettlesAfterSteadyReadings() async {
        var monitor = PlacementMonitor()
        let start = Date(timeIntervalSince1970: 0)
        var last = PlacementReading(state: .waiting)
        for index in 0 ... 7 {
            last = monitor.add(
                sample(128 + Double(index % 2)),
                stable: true,
                at: start.addingTimeInterval(Double(index) * 0.25),
            )
        }
        XCTAssertEqual(last.state, .settled)
        XCTAssertEqual(last.steadyFraction, 1)
    }

    func testMotionAndJumpsRestartTheRun() async {
        var monitor = PlacementMonitor()
        let start = Date(timeIntervalSince1970: 0)
        _ = monitor.add(sample(128), stable: true, at: start)
        XCTAssertEqual(monitor.add(sample(128), stable: false, at: start.addingTimeInterval(0.25)).state, .moving)
        _ = monitor.add(sample(128), stable: true, at: start.addingTimeInterval(0.5))
        let jumped = monitor.add(sample(90), stable: true, at: start.addingTimeInterval(1.9))
        XCTAssertEqual(jumped.state, .settling)
        XCTAssertEqual(jumped.steadyFraction, 0)
    }

    func testDarkAndSilentStates() async {
        var monitor = PlacementMonitor()
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(monitor.tick(at: start).state, .waiting)
        XCTAssertEqual(monitor.add(sample(1), stable: true, at: start).state, .tooDark)
        _ = monitor.add(sample(128), stable: true, at: start.addingTimeInterval(0.1))
        XCTAssertEqual(monitor.tick(at: start.addingTimeInterval(2)).state, .moving)
    }

    private func sample(_ y: Double) -> MeasurementSample {
        MeasurementSample(
            xyz: XYZ(x: y * 0.95, y: y, z: y * 1.09),
            lux: y,
        )
    }
}
