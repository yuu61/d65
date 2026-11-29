import D65Display
import XCTest

final class MCCSCapabilitiesTests: XCTestCase {
    func testLenientParsing() throws {
        let runTogether =
            try XCTUnwrap(MCCSCapabilities("prot(monitor) type(lcd) vcp(10121416 14(010B) 60(0f11)) mccs_ver(2.1)"))
        XCTAssertTrue([0x10, 0x12, 0x14, 0x16, 0x60].allSatisfy(runTogether.supports))
        XCTAssertEqual(runTogether.values(for: 0x14), [0x01, 0x0B])
        XCTAssertEqual(runTogether.values(for: 0x60), [0x0F, 0x11])
        XCTAssertEqual(runTogether.mccsVersion, "2.1")

        let nested = try XCTUnwrap(MCCSCapabilities("(vcp(02 10 DC(00 02 03 (05)) DF) model(X))\0\0"))
        XCTAssertEqual(nested.values(for: 0xDC), [0x00, 0x02, 0x03, 0x05])
        XCTAssertTrue(nested.supports(0xDF))
        XCTAssertEqual(nested.model, "X")

        XCTAssertNil(MCCSCapabilities("(prot(monitor)type(lcd))"), "no vcp section")
    }

    /// Captured from the HAN K27 over USB-C on 2026-10-25 with `d65 ddc capabilities`.
    func testHANK27CapabilitiesString() throws {
        let raw = "(prot(monitor)type(lcd)MStarcmds(01 02 03 07 0C E3 F3)"
            + "vcp(02 04 05 08 10 12 14(05 08 0B 0C) 16 18 1A 52 60( 11 12 0F) AA(01 02) AC AE B2 B6 C6 C8 C9"
            + " D6(01 04 05) DC(00 02 03 05 ) DF FD)"
            + "mccs_ver(2.1)mswhql(1))"
        let k27 = try XCTUnwrap(MCCSCapabilities(raw))
        XCTAssertEqual(
            k27.commands,
            [0x01, 0x02, 0x03, 0x07, 0x0C, 0xE3, 0xF3],
            "recovered from the glued MStarcmds key",
        )
        XCTAssertEqual(k27.fields["unlabelled"], "MStar")
        XCTAssertEqual(k27.mccsVersion, "2.1")
        XCTAssertEqual(k27.values(for: 0x14), [0x05, 0x08, 0x0B, 0x0C])
        XCTAssertEqual(k27.values(for: 0x60), [0x11, 0x12, 0x0F])
        XCTAssertEqual(k27.values(for: 0xDC), [0x00, 0x02, 0x03, 0x05])
        XCTAssertTrue(k27.supports(0x52) && k27.supports(0x02), "change notification is available")
        for unlisted: UInt8 in [0x0B, 0x0C, 0x6C, 0x6E, 0x70, 0x8A] {
            XCTAssertFalse(k27.supports(unlisted), String(format: "0x%02X is not advertised", unlisted))
        }
    }

    func testVocabulary() {
        XCTAssertEqual(MCCS.name(of: 0x0B), "Colour Temperature Increment")
        XCTAssertEqual(MCCS.name(of: 0x6C), "Video Black Level: Red")
        XCTAssertEqual(MCCS.name(of: 0x52), "Active Control")
        XCTAssertEqual(MCCS.presetName(0x05), "6500 K")
        XCTAssertEqual(MCCS.presetName(0x0B), "User 1")
        XCTAssertTrue(MCCS.disruptive.contains(0x60))
        XCTAssertFalse(MCCS.guardedSettings.contains { $0.code == MCCS.luminance })
    }
}
