import D65Display
import Foundation
import XCTest

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.withLock { count }
    }

    func increment() {
        lock.withLock { count += 1 }
    }
}

final class DDCProtocolTests: XCTestCase {
    private let capabilityString = "(prot(monitor)type(LCD)model(K27)cmds(01 02 03 07 0C E3 F3)"
        + "vcp(02 04 05 08 10 12 14(05 08 0B) 16 18 1A 52 60(0F 11 12) 6C 6E 70 AC AE B6 C8 C9 D6(01 04) DC DF)"
        + "mccs_ver(2.2)mswhql(1))"

    func testReadAndWriteRoundTripThroughChecksummedPackets() {
        let monitor = FakeMonitor(values: [0x12: (50, 100)], capabilities: "")
        let (ddc, _) = endpoint(monitor)
        XCTAssertEqual(ddc.read(0x12), DDCValue(current: 50, maximum: 100))
        XCTAssertTrue(ddc.write(0x12, value: 65))
        XCTAssertEqual(monitor.value(0x12), 65, "the Set VCP packet must carry the host-address checksum")
        XCTAssertEqual(ddc.read(0x12)?.current, 65)
        XCTAssertNil(ddc.read(0x8A), "unsupported codes answer with a non-zero result")
    }

    func testCapabilitiesAreAssembledFromChunksParsedAndCached() throws {
        let monitor = FakeMonitor(values: [:], capabilities: capabilityString)
        let (ddc, _) = endpoint(monitor)
        let capabilities = try XCTUnwrap(ddc.capabilities())
        XCTAssertEqual(capabilities.raw, capabilityString)
        XCTAssertEqual(
            ddc.statistics.exchanges,
            (capabilityString.utf8.count + 31) / 32 + 1,
            "chunks plus the empty terminator",
        )
        XCTAssertEqual(capabilities.model, "K27")
        XCTAssertEqual(capabilities.mccsVersion, "2.2")
        XCTAssertEqual(capabilities.values(for: 0x14), [0x05, 0x08, 0x0B])
        XCTAssertEqual(capabilities.values(for: 0x60), [0x0F, 0x11, 0x12])
        XCTAssertNil(capabilities.values(for: 0x10), "continuous controls list no values")
        XCTAssertTrue(capabilities.supports(0xDC))
        XCTAssertFalse(capabilities.supports(0x0C))
        XCTAssertEqual(capabilities.commands, [0x01, 0x02, 0x03, 0x07, 0x0C, 0xE3, 0xF3])
        let exchanges = ddc.statistics.exchanges
        XCTAssertNotNil(ddc.capabilities())
        XCTAssertEqual(ddc.statistics.exchanges, exchanges, "read once per endpoint")
    }

    func testCapabilitiesFallBackToTheGetChecksumQuirk() {
        let monitor = FakeMonitor(values: [:], capabilities: capabilityString)
        monitor.capabilitiesSeed = 0x6E
        let (ddc, _) = endpoint(monitor)
        XCTAssertEqual(ddc.capabilities()?.model, "K27")
    }

    func testCapabilitiesRejectAReplyForTheWrongOffset() {
        let monitor = FakeMonitor(values: [:], capabilities: capabilityString)
        monitor.capabilitiesOffsetSkew = 32
        let (ddc, _) = endpoint(monitor)
        XCTAssertNil(ddc.readCapabilitiesString())
    }

    func testExchangesAreSpacedByTheMinimumInterval() throws {
        let monitor = FakeMonitor(values: [0x10: (30, 100), 0x12: (50, 100)], capabilities: "")
        let (ddc, _) = endpoint(monitor)
        _ = ddc.read(0x10)
        let firstReplyAt = try XCTUnwrap(monitor.readTimes.last)
        _ = ddc.read(0x12)
        let secondRequestAt = monitor.writeTimes[2]
        XCTAssertGreaterThanOrEqual(secondRequestAt - firstReplyAt, 0.05)
    }

    func testStatisticsCountRetriesAndConsecutiveFailures() {
        let monitor = FakeMonitor(values: [0x12: (50, 100)], capabilities: "")
        let (ddc, _) = endpoint(monitor)
        monitor.setFailingReads(2)
        XCTAssertNotNil(ddc.read(0x12))
        XCTAssertEqual(ddc.statistics.retries, 2)
        monitor.setFailingReads(8)
        XCTAssertNil(ddc.read(0x12))
        XCTAssertNil(ddc.read(0x12))
        XCTAssertEqual(ddc.statistics.consecutiveFailures, 2)
        XCTAssertEqual(ddc.statistics.failures, 2)
        XCTAssertNotNil(ddc.read(0x12))
        XCTAssertEqual(ddc.statistics.consecutiveFailures, 0)
        XCTAssertGreaterThan(ddc.statistics.longestDuration, 0)
    }

    func testConcurrentCallersNeverInterleaveOnOneEndpoint() {
        let monitor = FakeMonitor(values: [0x10: (30, 100), 0x12: (50, 100), 0x14: (5, 12)], capabilities: "")
        // Real (tiny) sleeps so unserialized callers would genuinely overlap.
        let timing = DDCTiming(
            sleep: { Thread.sleep(forTimeInterval: $0 / 100) },
            now: { ProcessInfo.processInfo.systemUptime },
            minimumInterval: 0.0005,
        )
        let ddc = DDCDisplay(transport: monitor, timing: timing)
        let codes: [UInt8] = [0x10, 0x12, 0x14]
        let expected: [UInt8: UInt16] = [0x10: 30, 0x12: 50, 0x14: 5]
        let mismatches = Counter()
        DispatchQueue.concurrentPerform(iterations: 48) { index in
            let code = codes[index % 3]
            if ddc.read(code)?.current != expected[code] {
                mismatches.increment()
            }
        }
        XCTAssertEqual(monitor.interleaved, 0)
        XCTAssertEqual(mismatches.value, 0)
        XCTAssertEqual(ddc.statistics.exchanges, 48)
    }

    private func endpoint(_ monitor: FakeMonitor) -> (DDCDisplay, VirtualClock) {
        let clock = VirtualClock()
        monitor.clock = clock
        return (DDCDisplay(transport: monitor, timing: clock.timing), clock)
    }
}
