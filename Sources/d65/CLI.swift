#if os(macOS)
import CoreGraphics
#endif
import D65Calibration
import D65Core
import D65Display
import D65Host
import D65Link
import Foundation

@main
struct D65CLI {
    @MainActor
    static func main() {
        var arguments = Array(CommandLine.arguments.dropFirst())
        guard let command = arguments.first else {
            printUsage()
            exit(0)
        }
        arguments.removeFirst()

        switch command {
        case "selftest":
            exit(SelfTest.runAll() ? 0 : 1)

        case "gains":
            runGains(arguments)

        case "cct":
            runCCT(arguments)

        case "target":
            runTarget(arguments)

        case "observers":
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

        case "error":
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

        case "verify":
            runVerification(arguments)

        case "display":
            runDisplay(arguments)

        case "serve":
            runServe(arguments)

        case "ddc":
            runDDC(arguments)

        case "-h", "--help", "help":
            printUsage()

        default:
            FileHandle.standardError.write(Data("unknown command: \(command)\n".utf8))
            printUsage()
            exit(2)
        }
    }

    static func printUsage() {
        print(
            """
            d65 — white-point gains for a display

            USAGE
              d65 selftest
                  Run the built-in checks (CIEDE2000 references, solver invariants).

              d65 gains <X> <Y> <Z> [--target-x <x>] [--target-y <y>] [--alpha <a>]
                  Per-channel gains that move a measured white to the target
                  chromaticity (D65 by default).

              d65 observers
                  List each observer's D65 target (computed from bundled CIE data for 2015).

              d65 error <x> <y> [--observer cie1931-2|cie2015-2|cie2015-10]
                  Distance of a white's chromaticity from D65, in CIEDE2000 and CAM16-UCS.

              d65 target <spectra.csv>
                  The display-specific white each observer sees as D65, measured in CIE 1931 2°, from the
                  display's primary spectra (CSV: wavelength, red, green, blue).

              d65 cct <x> <y>
                  Correlated colour temperature of a chromaticity.

              d65 verify <preDeltaE> <postDeltaE> [--luminance-scale <s>]
                  Apply the quality gate and print the verdict.

              d65 display list
                  List display IDs for --display-id. (macOS and Windows)

              d65 display probe [--display-id <id>]
                  Read the current gamma table of the selected display (no changes). (macOS and Windows)

              d65 display apply --r <g> --g <g> --b <g> [--alpha <a>]
                  Scale the selected display's gamma table by the given gains.

              d65 display reset [--display-id <id>]
                  macOS: restore the system ColorSync display settings. Windows: write a neutral gamma ramp.

              d65 serve [--port <p>] [--display-id <id>] [--apply] [--metric ciede2000|cam16-ucs]
                        [--viewer cie2015-2|cie2015-10 --spectra <file.csv>]
                  Advertise _d65._tcp and solve gains from probe measurements. (macOS and Windows)

              d65 ddc probe [--display-id <id>]
                  Read the guarded settings, gains, input, display mode and MCCS version, with timings.
                  (macOS and Windows)

              d65 ddc capabilities [--display-id <id>]
                  Read and parse the monitor's MCCS capabilities string. (macOS and Windows)

              d65 ddc gain --r <n> --g <n> --b <n>
                  Write RGB gain (VCP 0x16/0x18/0x1A) and verify the read-back.
            """,
        )
    }

    static func selectedObserver(_ arguments: [String]) -> Observer {
        guard let index = arguments.firstIndex(of: "--observer") else {
            return .cie1931TwoDegree
        }
        let names: [String: Observer] = [
            "cie1931-2": .cie1931TwoDegree,
            "cie2015-2": .cie2015TwoDegree,
            "cie2015-10": .cie2015TenDegree,
        ]
        guard index + 1 < arguments.count, let observer = names[arguments[index + 1]] else {
            fail("--observer expects cie1931-2, cie2015-2 or cie2015-10; input xy must already use that observer")
        }
        return observer
    }

    static func selectedDisplayID(_ options: [String: Double]) -> UInt32 {
        guard let id = options["display-id"] else {
            #if os(macOS)
            return CGMainDisplayID()
            #else
            return 0
            #endif
        }
        guard id.isFinite, id.rounded() == id, id >= 0, id <= Double(UInt32.max) else {
            fail("invalid display ID")
        }
        return UInt32(id)
    }

    /// `git describe` of the working directory, or "unknown" outside a checkout.
    static func gitRevision() -> String {
        let process = Process()
        #if os(Windows)
        process
            .executableURL = URL(fileURLWithPath: ProcessInfo.processInfo
                .environment["ComSpec"] ?? "C:\\Windows\\System32\\cmd.exe")
        process.arguments = ["/c", "git describe --always --dirty"]
        #else
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["describe", "--always", "--dirty"]
        #endif
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else {
            return "unknown"
        }
        process.waitUntilExit()
        let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return process.terminationStatus == 0 && !text.isEmpty ? text : "unknown"
    }

    // MARK: - Parsing

    static func parseDoubles(_ arguments: [String], expected: Int) -> [Double]? {
        let positional = arguments.prefix { !$0.hasPrefix("--") }
        guard positional.count == expected else {
            return nil
        }
        let values = positional.compactMap(Double.init)
        return values.count == expected ? values : nil
    }

    static func parseOptions(_ arguments: [String]) -> [String: Double] {
        var options: [String: Double] = [:]
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument.hasPrefix("--"), index + 1 < arguments.count, let value = Double(arguments[index + 1]) {
                options[String(argument.dropFirst(2))] = value
                index += 2
            } else {
                index += 1
            }
        }
        return options
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(2)
    }
}
