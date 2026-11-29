import Foundation

/// Row-major 3×3 matrix.
public struct Matrix3x3: Equatable, Sendable {
    public static let identity = Self([1, 0, 0, 0, 1, 0, 0, 0, 1])

    public var elements: [Double] // 9 elements, row-major

    public var determinant: Double {
        elements[0] * (elements[4] * elements[8] - elements[5] * elements[7])
            - elements[1] * (elements[3] * elements[8] - elements[5] * elements[6])
            + elements[2] * (elements[3] * elements[7] - elements[4] * elements[6])
    }

    public init(_ elements: [Double]) {
        precondition(elements.count == 9, "Matrix3x3 needs 9 elements")
        self.elements = elements
    }

    public func multiplied(by v: XYZ) -> XYZ {
        XYZ(
            x: elements[0] * v.x + elements[1] * v.y + elements[2] * v.z,
            y: elements[3] * v.x + elements[4] * v.y + elements[5] * v.z,
            z: elements[6] * v.x + elements[7] * v.y + elements[8] * v.z,
        )
    }

    public func multiplied(by other: Self) -> Self {
        var result = [Double](repeating: 0, count: 9)
        for row in 0 ..< 3 {
            for column in 0 ..< 3 {
                var sum = 0.0
                for inner in 0 ..< 3 {
                    sum += self[row, inner] * other[inner, column]
                }
                result[row * 3 + column] = sum
            }
        }
        return Self(result)
    }

    public func inverted() -> Self? {
        let det = determinant
        guard abs(det) > 1e-12 else {
            return nil
        }
        let inv = [
            (elements[4] * elements[8] - elements[5] * elements[7]) / det,
            (elements[2] * elements[7] - elements[1] * elements[8]) / det,
            (elements[1] * elements[5] - elements[2] * elements[4]) / det,
            (elements[5] * elements[6] - elements[3] * elements[8]) / det,
            (elements[0] * elements[8] - elements[2] * elements[6]) / det,
            (elements[2] * elements[3] - elements[0] * elements[5]) / det,
            (elements[3] * elements[7] - elements[4] * elements[6]) / det,
            (elements[1] * elements[6] - elements[0] * elements[7]) / det,
            (elements[0] * elements[4] - elements[1] * elements[3]) / det,
        ]
        return Self(inv)
    }

    public subscript(row: Int, column: Int) -> Double {
        get { elements[row * 3 + column] }
        set { elements[row * 3 + column] = newValue }
    }
}

/// Chromaticities of a display's primaries and its reference white.
public struct DisplayPrimaries: Sendable {
    public static let sRGB = Self(
        red: Chromaticity(x: 0.640, y: 0.330),
        green: Chromaticity(x: 0.300, y: 0.600),
        blue: Chromaticity(x: 0.150, y: 0.060),
        white: .d65,
    )

    public static let displayP3 = Self(
        red: Chromaticity(x: 0.680, y: 0.320),
        green: Chromaticity(x: 0.265, y: 0.690),
        blue: Chromaticity(x: 0.150, y: 0.060),
        white: .d65,
    )

    public var red: Chromaticity
    public var green: Chromaticity
    public var blue: Chromaticity
    public var white: Chromaticity

    public init(red: Chromaticity, green: Chromaticity, blue: Chromaticity, white: Chromaticity) {
        self.red = red
        self.green = green
        self.blue = blue
        self.white = white
    }

    /// Linear RGB → XYZ.
    public func rgbToXYZ() -> Matrix3x3 {
        let unscaled = Matrix3x3([
            red.x / red.y, green.x / green.y, blue.x / blue.y,
            1, 1, 1,
            (1 - red.x - red.y) / red.y, (1 - green.x - green.y) / green.y, (1 - blue.x - blue.y) / blue.y,
        ])
        guard let inverse = unscaled.inverted() else {
            return .identity
        }
        let weights = inverse.multiplied(by: white.xyz())
        let scale = Matrix3x3([
            weights.x, 0, 0,
            0, weights.y, 0,
            0, 0, weights.z,
        ])
        return unscaled.multiplied(by: scale)
    }

    public func xyzToRGB() -> Matrix3x3 {
        rgbToXYZ().inverted() ?? .identity
    }
}

/// Works out the channel gains that bring a display's measured white onto a target, and what white
/// a given set of gains should produce.
public enum WhitePointSolver {
    /// Per-channel gains that move a measured white point onto `target`.
    ///
    /// The correction is computed in linear RGB space, because that is where
    /// the gains are applied: `XYZ = M · RGB`, so `gains = (M⁻¹·target) / (M⁻¹·measured)`
    /// componentwise. The result is attenuated so the brightest channel is 1
    /// and no channel exceeds it.
    public static func gains(
        measuredWhite: XYZ,
        target: Chromaticity = .d65,
        primaries: DisplayPrimaries = .sRGB,
    ) -> RGBGains {
        guard measuredWhite.y > 0 else {
            return .identity
        }

        let toRGB = primaries.xyzToRGB()
        let measuredRGB = toRGB.multiplied(by: measuredWhite)
        let targetRGB = toRGB.multiplied(by: target.xyz(luminance: measuredWhite.y))

        func ratio(_ target: Double, _ measured: Double) -> Double {
            guard measured > 1e-9, target > 0 else {
                return 1
            }
            return target / measured
        }

        let raw = RGBGains(
            r: ratio(targetRGB.x, measuredRGB.x),
            g: ratio(targetRGB.y, measuredRGB.y),
            b: ratio(targetRGB.z, measuredRGB.z),
        )
        return raw.attenuated()
    }

    /// Predicted white point after applying `gains` to a display whose white
    /// currently measures `measuredWhite`.
    public static func predictedWhite(
        after gains: RGBGains,
        measuredWhite: XYZ,
        primaries: DisplayPrimaries = .sRGB,
    ) -> XYZ {
        let toRGB = primaries.xyzToRGB()
        let rgb = toRGB.multiplied(by: measuredWhite)
        let corrected = XYZ(x: rgb.x * gains.r, y: rgb.y * gains.g, z: rgb.z * gains.b)
        return primaries.rgbToXYZ().multiplied(by: corrected)
    }
}
