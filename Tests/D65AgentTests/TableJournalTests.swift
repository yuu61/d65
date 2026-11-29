import D65Agent
import D65Core
import D65Display
import Foundation
import XCTest

/// A ramp that, like Windows', stays on the display after the process that wrote it is gone.
private final class PersistentRamp: TransferTableBackend, @unchecked Sendable {
    let original = DisplayTransferSnapshot(
        displayID: 2,
        red: [0, 0.25, 0.5, 0.75, 1],
        green: [0, 0.25, 0.5, 0.75, 1],
        blue: [0, 0.25, 0.5, 0.75, 1],
    )
    var table: DisplayTransferSnapshot
    var failWrites = false

    var isOriginal: Bool {
        table.blue == original.blue && table.red == original.red
    }

    init() {
        table = original
    }

    func probe() -> DisplayTransferSnapshot {
        table
    }

    func restore(_ snapshot: DisplayTransferSnapshot) throws {
        if failWrites {
            throw CocoaError(.fileWriteUnknown)
        }
        table = snapshot
    }
}

/// Every test is async: corelibs XCTest on Windows (Swift 6.1) can't call a synchronous test
/// method of a @MainActor test case.
@MainActor
final class TableJournalTests: XCTestCase {
    private let gains = RGBGains(r: 0.98, g: 1, b: 0.9)
    private var temporaryURL: URL?

    /// The journal file of the running test, in a directory of its own.
    private var url: URL {
        get throws {
            try XCTUnwrap(temporaryURL)
        }
    }

    // swiftlint:disable:next unneeded_throws_rethrows - overrides a throwing @objc XCTest method
    override func setUp() async throws {
        temporaryURL = FileManager.default
            .temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "/TableJournal.json")
    }

    // swiftlint:disable:next unneeded_throws_rethrows - overrides a throwing @objc XCTest method
    override func tearDown() async throws {
        if let temporaryURL {
            try? FileManager.default.removeItem(at: temporaryURL.deletingLastPathComponent())
        }
    }

    func testARestartDoesNotCompoundTheCorrection() async throws {
        let ramp = PersistentRamp()
        let corrected = try crashedRun(on: ramp)

        let journal = try TableJournal(url: url)
        let hold = CorrectionHold(backend: JournaledTransferTable(ramp, identity: "uuid-1", journal: journal))
        try hold.hold(gains, gamma: 2.2)
        XCTAssertEqual(ramp.table.blue, corrected.blue, "the correction scales the recorded original, not its own ramp")
        try hold.release()
        XCTAssertTrue(ramp.isOriginal, "release returns the display's own ramp")
        XCTAssertNil(journal.entry(for: "uuid-1"))
    }

    func testRecoveryPutsBackTheOriginalAnEarlierRunLeft() async throws {
        let ramp = PersistentRamp()
        _ = try crashedRun(on: ramp)
        let journal = try TableJournal(url: url)
        XCTAssertEqual(journal.recoverLeftovers(online: ["uuid-1"]) { _ in ramp }, [.restored(identity: "uuid-1")])
        XCTAssertTrue(ramp.isOriginal)
        XCTAssertNil(try TableJournal(url: url).entry(for: "uuid-1"), "the record is gone from disk too")
    }

    func testARampSomeoneElseSetSinceIsLeftAlone() async throws {
        let ramp = PersistentRamp()
        _ = try crashedRun(on: ramp)
        let theirs = DisplayTransferSnapshot(
            displayID: 2,
            red: [0, 0.3, 0.55, 0.8, 1],
            green: [0, 0.3, 0.55, 0.8, 1],
            blue: [0, 0.3, 0.55, 0.8, 1],
        )
        ramp.table = theirs
        let journal = try TableJournal(url: url)
        XCTAssertEqual(journal.recoverLeftovers(online: ["uuid-1"]) { _ in ramp }, [.superseded(identity: "uuid-1")])
        XCTAssertEqual(ramp.table.blue, theirs.blue)

        let hold = CorrectionHold(backend: JournaledTransferTable(ramp, identity: "uuid-1", journal: journal))
        try hold.hold(gains, gamma: 2.2)
        try hold.release()
        XCTAssertEqual(ramp.table.blue, theirs.blue, "their ramp is the original now")
    }

    func testACaptureSeesThroughARampThatSurvivedWithoutRecovery() async throws {
        let ramp = PersistentRamp()
        let corrected = try crashedRun(on: ramp)
        // The display was offline at start, so recovery kept its record; it returns with D65's ramp.
        let journal = try TableJournal(url: url)
        XCTAssertEqual(journal.recoverLeftovers(online: []) { _ in ramp }, [])
        XCTAssertNotNil(journal.entry(for: "uuid-1"))
        let backend = JournaledTransferTable(ramp, identity: "uuid-1", journal: journal)
        XCTAssertEqual(try backend.probe().blue, ramp.original.blue)
        XCTAssertEqual(ramp.table.blue, corrected.blue, "a capture alone doesn't write")
    }

    func testAWriteIsRecordedBeforeItReachesTheDisplay() async throws {
        let ramp = PersistentRamp()
        ramp.failWrites = true
        let journal = try TableJournal(url: url)
        let hold = CorrectionHold(backend: JournaledTransferTable(ramp, identity: "uuid-1", journal: journal))
        XCTAssertThrowsError(try hold.hold(gains, gamma: 2.2))
        XCTAssertNotNil(journal.entry(for: "uuid-1"), "recorded first, in case the write lands before the process dies")
        ramp.failWrites = false
        XCTAssertEqual(
            try TableJournal(url: url).recoverLeftovers(online: ["uuid-1"]) { _ in ramp },
            [.superseded(identity: "uuid-1")],
            "the write never landed, so there is nothing to undo",
        )
        XCTAssertTrue(ramp.isOriginal)
    }

    func testMatchingAllowsSixteenBitRounding() async {
        let written = TableJournal.Table(DisplayTransferSnapshot(
            displayID: 2,
            red: [0, 0.5, 1],
            green: [0, 0.5, 1],
            blue: [0, 0.4, 0.9],
        ))
        let read = DisplayTransferSnapshot(
            displayID: 2,
            red: [0, (0.5 * 65_535).rounded() / 65_535, 1],
            green: [0, 0.5, 1],
            blue: [0, (0.4 * 65_535).rounded() / 65_535, 0.9],
        )
        XCTAssertTrue(TableJournal.matches(read, written))
        let moved = DisplayTransferSnapshot(
            displayID: 2,
            red: [0, 0.5, 1],
            green: [0, 0.5, 1],
            blue: [0, 0.4 + 3.0 / 65_535, 0.9],
        )
        XCTAssertFalse(TableJournal.matches(moved, written))
    }

    /// A run that held a correction on `ramp` and then died without restoring it.
    private func crashedRun(on ramp: PersistentRamp) throws -> DisplayTransferSnapshot {
        let hold = try CorrectionHold(backend: JournaledTransferTable(
            ramp,
            identity: "uuid-1",
            journal: TableJournal(url: url),
        ))
        try hold.hold(gains, gamma: 2.2)
        XCTAssertFalse(ramp.isOriginal)
        return ramp.table
    }
}
