import D65Display
import XCTest

final class DDCRegistryTests: XCTestCase {
    private final class Bus: @unchecked Sendable {
        var candidates: [DDCCandidate] = []
        var transportsMade = 0

        func candidate(_ entryID: UInt64, _ identity: EDIDIdentity) -> DDCCandidate {
            DDCCandidate(entryID: entryID, edid: identity) { [self] in
                transportsMade += 1
                return FakeMonitor(values: [0x12: (50, 100)], capabilities: "")
            }
        }
    }

    private let k27 = EDIDIdentity(vendor: 0x202E, product: 0x2700, serial: 0)

    func testEDIDIdentityValidatesAndDecodes() throws {
        let identity = try XCTUnwrap(EDIDIdentity(edid: edid(serial: 0x0102_0304)))
        XCTAssertEqual(identity, EDIDIdentity(vendor: 0x202E, product: 0x2700, serial: 0x0102_0304))
        var corrupt = edid()
        corrupt[20] ^= 1
        XCTAssertNil(EDIDIdentity(edid: corrupt), "bad checksum")
        var header = edid()
        header[0] = 1
        XCTAssertNil(EDIDIdentity(edid: header))
    }

    func testMatchesAreCachedAndInvalidationKeepsTheSharedEndpoint() {
        let bus = Bus(), clock = VirtualClock()
        bus.candidates = [bus.candidate(7, k27), bus.candidate(8, EDIDIdentity(vendor: 1, product: 2, serial: 3))]
        let registry = registry(bus, clock: clock)
        let first = registry.display(for: 2)
        XCTAssertNotNil(first)
        XCTAssertIdentical(registry.display(for: 2), first)
        XCTAssertEqual(registry.enumerationCount, 1)
        registry.invalidate()
        XCTAssertIdentical(registry.display(for: 2), first, "same endpoint, same lock")
        XCTAssertEqual(registry.enumerationCount, 2)
        XCTAssertEqual(bus.transportsMade, 1)
    }

    func testAmbiguousPanelsAreRefusedAndMissingMatchesExpire() {
        let bus = Bus(), clock = VirtualClock()
        bus.candidates = [bus.candidate(7, k27), bus.candidate(9, k27)]
        let registry = registry(bus, clock: clock)
        XCTAssertNil(registry.display(for: 2), "two identical serial-less panels")
        XCTAssertNil(registry.display(for: 2))
        XCTAssertEqual(registry.enumerationCount, 1, "negative result cached")
        bus.candidates = [bus.candidate(7, k27)]
        clock.advance(registry.missingLifetime + 1)
        XCTAssertNotNil(registry.display(for: 2))
        XCTAssertEqual(registry.enumerationCount, 2)
    }

    func testRepeatedFailuresRebuildTheEndpoint() throws {
        let bus = Bus(), clock = VirtualClock()
        let failing = FakeMonitor(values: [0x12: (50, 100)], capabilities: "")
        failing.setFailingReads(100)
        bus.candidates = [
            DDCCandidate(entryID: 7, edid: k27) {
                bus.transportsMade += 1
                return failing
            },
        ]
        let registry = registry(bus, clock: clock)
        let first = try XCTUnwrap(registry.display(for: 2))
        for _ in 0 ..< registry.failureThreshold {
            XCTAssertNil(first.read(0x12))
        }
        bus.candidates = [bus.candidate(7, k27)]
        let rebuilt = try XCTUnwrap(registry.display(for: 2))
        XCTAssertNotIdentical(rebuilt, first)
        XCTAssertEqual(rebuilt.read(0x12)?.current, 50)
    }

    private func edid(vendor: (UInt8, UInt8) = (0x20, 0x2E), product: UInt16 = 0x2700, serial: UInt32 = 0) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 128)
        bytes[0 ..< 8] = [0, 255, 255, 255, 255, 255, 255, 0]
        bytes[8] = vendor.0
        bytes[9] = vendor.1
        bytes[10] = UInt8(product & 255)
        bytes[11] = UInt8(product >> 8)
        for offset in 0 ..< 4 {
            bytes[12 + offset] = UInt8((serial >> (8 * UInt32(offset))) & 255)
        }
        bytes[127] = UInt8((256 - bytes.prefix(127).reduce(0) { ($0 + Int($1)) & 255 }) & 255)
        return bytes
    }

    private func registry(_ bus: Bus, clock: VirtualClock) -> DDCRegistry {
        let identity = k27
        return DDCRegistry(
            enumerate: { bus.candidates },
            identify: { id in id == 2 ? identity : nil },
            timing: clock.timing,
        )
    }
}
