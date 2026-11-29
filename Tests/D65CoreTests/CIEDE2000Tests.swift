import D65Core
import XCTest

final class CIEDE2000Tests: XCTestCase {
    /// Test pairs from Sharma, Wu & Dalal (2005), table 1.
    func testSharmaReferencePairs() {
        struct ReferencePair {
            let lhs: Lab
            let rhs: Lab
            let expected: Double
        }
        let pairs = [
            ReferencePair(
                lhs: Lab(l: 50.0000, a: 2.6772, b: -79.7751),
                rhs: Lab(l: 50.0000, a: 0.0000, b: -82.7485),
                expected: 2.0425,
            ),
            ReferencePair(
                lhs: Lab(l: 50.0000, a: 3.1571, b: -77.2803),
                rhs: Lab(l: 50.0000, a: 0.0000, b: -82.7485),
                expected: 2.8615,
            ),
            ReferencePair(
                lhs: Lab(l: 50.0000, a: 2.8361, b: -74.0200),
                rhs: Lab(l: 50.0000, a: 0.0000, b: -82.7485),
                expected: 3.4412,
            ),
            ReferencePair(
                lhs: Lab(l: 50.0000, a: -1.3802, b: -84.2814),
                rhs: Lab(l: 50.0000, a: 0.0000, b: -82.7485),
                expected: 1.0000,
            ),
            ReferencePair(
                lhs: Lab(l: 50.0000, a: -1.1848, b: -84.8006),
                rhs: Lab(l: 50.0000, a: 0.0000, b: -82.7485),
                expected: 1.0000,
            ),
        ]

        for pair in pairs {
            XCTAssertEqual(ColorDifference.deltaE00(pair.lhs, pair.rhs), pair.expected, accuracy: 1e-4)
            XCTAssertEqual(ColorDifference.deltaE00(pair.rhs, pair.lhs), pair.expected, accuracy: 1e-4)
        }
    }

    func testIdenticalColoursHaveZeroDifference() {
        let lab = Lab(l: 42, a: 3, b: -7)
        XCTAssertEqual(ColorDifference.deltaE00(lab, lab), 0, accuracy: 1e-12)
    }

    func testD65WhiteIsNeutralInLab() {
        let lab = Lab(xyz: Chromaticity.d65.xyz())
        XCTAssertEqual(lab.a, 0, accuracy: 1e-9)
        XCTAssertEqual(lab.b, 0, accuracy: 1e-9)
        XCTAssertEqual(lab.l, 100, accuracy: 1e-9)
    }

    func testCCTApproximation() {
        XCTAssertEqual(Chromaticity.d65.correlatedColorTemperature(), 6_500, accuracy: 60)
    }
}
