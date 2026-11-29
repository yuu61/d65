import D65Calibration
import XCTest

/// A clock that stops at its `pauseAt`-th sleep until the test releases it, so a test can act
/// while a run is in progress.
@MainActor
private final class PausingClock: ImmediateClock {
    let pauseAt: Int
    var count = 0
    var paused = false
    var continuation: CheckedContinuation<Void, Never>?
    var waiter: CheckedContinuation<Void, Never>?

    init(pauseAt: Int) {
        self.pauseAt = pauseAt
    }

    override func sleep(seconds: Double) async {
        count += 1
        now.addTimeInterval(seconds)
        if count == pauseAt {
            await withCheckedContinuation { sleeper in
                continuation = sleeper
                paused = true
                waiter?.resume()
                waiter = nil
            }
        }
    }

    func waitForPause() async {
        if paused {
            return
        }
        await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

/// A run cancelled while it is measuring, and a second run started while the first one is.
extension CalibrationEngineTests {
    func testCancellationRestoresAndRecordsCancelledOutcome() async throws {
        let fixture = Fixture()
        let clock = PausingClock(pauseAt: 13)
        let task = Task { @MainActor in
            try await fixture.engine.run(
                configuration: .init(mode: .gammaTest),
                boundaries: .init(
                    display: fixture.display,
                    probe: fixture.probe,
                    presenter: fixture.presenter,
                    clock: clock,
                ),
                recorder: fixture.recorder,
                softwareRevision: "test",
            )
        }
        await clock.waitForPause()
        task.cancel()
        clock.release()
        let record = try await task.value
        XCTAssertEqual(record.outcome, .cancelled)
        XCTAssertEqual(fixture.display.restores, 1)
        XCTAssertTrue(fixture.presenter.closed)
    }

    func testBusyEngineRejectsSecondRunWithoutTouchingHardware() async throws {
        let fixture = Fixture()
        let clock = PausingClock(pauseAt: 1)
        let task = Task { @MainActor in
            try await fixture.engine.run(
                configuration: .init(),
                boundaries: .init(
                    display: fixture.display,
                    probe: fixture.probe,
                    presenter: fixture.presenter,
                    clock: clock,
                ),
                recorder: fixture.recorder,
                softwareRevision: "test",
            )
        }
        await clock.waitForPause()
        do {
            _ = try await fixture.run(.measureOnly)
            XCTFail("second run accepted")
        } catch { XCTAssertEqual(error as? CalibrationError, .busy) }
        task.cancel()
        clock.release()
        _ = try await task.value
        XCTAssertEqual(fixture.display.begins, 1)
    }
}
