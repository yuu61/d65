import D65Agent
import D65Calibration
import D65Core
import D65Display
import XCTest

private final class MemoryBackend: TransferTableBackend, @unchecked Sendable {
    var table = DisplayTransferSnapshot(displayID: 1, red: [0, 0.5, 1], green: [0, 0.5, 1], blue: [0, 0.5, 1])
    let original: DisplayTransferSnapshot

    var isOriginal: Bool {
        table.blue == original.blue
    }

    init() {
        original = table
    }

    func probe() throws -> DisplayTransferSnapshot {
        table
    }

    func restore(_ snapshot: DisplayTransferSnapshot) throws {
        table = snapshot
    }
}

@MainActor
final class CorrectionHoldTests: XCTestCase {
    func testPreviewKeepPauseAndRelease() async throws {
        let backend = MemoryBackend()
        let hold = CorrectionHold(backend: backend)
        try hold.preview(RGBGains(r: 1, g: 1, b: 0.85), gamma: 2.2)
        XCTAssertEqual(hold.state, .previewing)
        XCTAssertFalse(backend.isOriginal)
        hold.keep()
        XCTAssertEqual(hold.state, .held)
        try hold.showOriginal(true)
        XCTAssertTrue(backend.isOriginal)
        try hold.showOriginal(false)
        XCTAssertFalse(backend.isOriginal)
        try hold.setPaused(true)
        XCTAssertEqual(hold.state, .paused)
        XCTAssertTrue(backend.isOriginal)
        try hold.setPaused(false)
        XCTAssertEqual(hold.state, .held)
        try hold.release()
        XCTAssertEqual(hold.state, .none)
        XCTAssertTrue(backend.isOriginal)
    }

    func testReassertDoesNotCompoundTheCorrection() async throws {
        let backend = MemoryBackend()
        let hold = CorrectionHold(backend: backend)
        try hold.hold(RGBGains(r: 1, g: 1, b: 0.8), gamma: 2.2)
        let corrected = backend.table.blue
        try hold.reassert()
        XCTAssertEqual(backend.table.blue, corrected)
    }
}
