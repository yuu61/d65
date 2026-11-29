import D65Calibration
import D65Core
import D65Display
import D65Host
import D65Link
import Foundation

/// gains, observers, error, cct, target and verify: colour maths only, the same on every platform.
extension D65CLI {
    static func runGains(_ arguments: [String]) {
        guard let values = parseDoubles(arguments, expected: 3) else {
            fail("gains expects three numbers: X Y Z")
        }
        let options = parseOptions(arguments)
        let target = Chromaticity(
            x: options["target-x"] ?? Chromaticity.d65.x,
            y: options["target-y"] ?? Chromaticity.d65.y,
        )
        let alpha = options["alpha"] ?? 1

        let measured = XYZ(x: values[0], y: values[1], z: values[2])
        let gains = WhitePointSolver.gains(measuredWhite: measured, target: target).blended(alpha: alpha)
        let predicted = WhitePointSolver.predictedWhite(after: gains, measuredWhite: measured)

        print(String(
            format: "measured   x=%.4f y=%.4f  CCT≈%.0f K",
            measured.chromaticity?.x ?? 0,
            measured.chromaticity?.y ?? 0,
            measured.chromaticity?.correlatedColorTemperature() ?? 0,
        ))
        print(String(format: "gains      R=%.4f G=%.4f B=%.4f  (alpha %.2f)", gains.r, gains.g, gains.b, alpha))
        if let predictedChromaticity = predicted.chromaticity {
            let deltaE = ColorDifference.deltaE00(measured, predicted)
            print(String(
                format: "predicted  x=%.4f y=%.4f  CCT≈%.0f K",
                predictedChromaticity.x,
                predictedChromaticity.y,
                predictedChromaticity.correlatedColorTemperature(),
            ))
            print(String(
                format: "ΔE00      %.3f  (measured → corrected, relative luminance ×%.3f)",
                deltaE,
                gains.luminanceScale,
            ))
        }
    }

    static func observerNamed(_ name: String) -> Observer? {
        ["cie1931-2": Observer.cie1931TwoDegree, "cie2015-2": .cie2015TwoDegree, "cie2015-10": .cie2015TenDegree][name]
    }

    static func loadSpectra(_ path: String) -> PrimarySpectra {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            fail("can't read \(path)")
        }
        do { return try PrimarySpectra(csv: text, source: URL(fileURLWithPath: path).lastPathComponent)
        } catch let error as PrimarySpectra
            .ImportError { fail("\(path): \(error.description)") } catch { fail("\(path): \(error)") }
    }

    static func runTarget(_ arguments: [String]) {
        guard let path = arguments.first else {
            fail("target expects a spectra CSV: wavelength, red, green, blue")
        }
        let spectra = loadSpectra(path)
        let range = "\(Int(spectra.range.lowerBound))–\(Int(spectra.range.upperBound))"
        let step = spectra.wavelengths[1] - spectra.wavelengths[0]
        print("spectra \(spectra.source): \(range) nm, step \(step) nm")
        for viewer in Observer.allCases {
            do {
                let target = try ObserverTransform.target(
                    measuredIn: .cie1931TwoDegree,
                    d65For: viewer,
                    spectra: spectra,
                )
                print(String(
                    format: "D65 for %-13@ x=%.5f y=%.5f   ΔE00 %.2f from standard D65",
                    viewer.rawValue,
                    target.x,
                    target.y,
                    WhiteErrorMetric.ciede2000.whiteError(target.xyz()),
                ))
            } catch { print("D65 for \(viewer.rawValue): \(error)") }
        }
        if
            let matrix = try? ObserverTransform.matrix(from: .cie1931TwoDegree, to: .cie2015TwoDegree, spectra: spectra)
        {
            print("XYZ(CIE 2015 2°) = M · XYZ(CIE 1931 2°) on this display:")
            for row in 0 ..< 3 {
                print(String(format: "  % .6f  % .6f  % .6f", matrix[row, 0], matrix[row, 1], matrix[row, 2]))
            }
        }
    }

    static func runObservers() {
        for observer in Observer.allCases {
            guard let target = observer.d65 else {
                fail("CIE data unavailable for \(observer.rawValue)")
            }
            let xyz = target.xyz()
            print(String(
                format: "%@  x=%.12f y=%.12f  XYZ(Y=1)=%.12f 1 %.12f",
                observer.rawValue,
                target.x,
                target.y,
                xyz.x,
                xyz.z,
            ))
        }
    }

    static func runWhiteError(_ arguments: [String]) {
        guard let values = parseDoubles(arguments, expected: 2) else {
            fail("error expects two numbers: x y")
        }
        let observer = selectedObserver(arguments)
        guard let target = observer.d65 else {
            fail("CIE data unavailable for \(observer.rawValue)")
        }
        let white = Chromaticity(x: values[0], y: values[1]).xyz()
        print("observer \(observer.rawValue)")
        for metric in WhiteErrorMetric.allCases {
            let label = metric.label.padding(toLength: 14, withPad: " ", startingAt: 0)
            print(label + String(format: "%7.3f   ", metric.whiteError(white, target: target)) + metric.definition)
        }
    }

    static func runCCT(_ arguments: [String]) {
        guard let values = parseDoubles(arguments, expected: 2) else {
            fail("cct expects two numbers: x y")
        }
        let chromaticity = Chromaticity(x: values[0], y: values[1])
        print(String(format: "%.0f K", chromaticity.correlatedColorTemperature()))
    }

    static func runVerification(_ arguments: [String]) {
        guard let values = parseDoubles(arguments, expected: 2) else {
            fail("verify expects two numbers: preDeltaE postDeltaE")
        }
        let options = parseOptions(arguments)
        let gate = QualityGate()
        let verdict = gate.verdict(
            preDeltaE: values[0],
            postDeltaE: values[1],
            luminanceScale: options["luminance-scale"] ?? 1,
        )
        print(verdict.rawValue)
    }
}
