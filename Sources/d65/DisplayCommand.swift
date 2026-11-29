#if os(macOS)
import AppKit
import D65MacRuntime
#elseif os(Windows)
import D65WindowsRuntime
import WinSDK
#endif
import D65Calibration
import D65Core
import D65Display
import D65Host
import D65Link
import Foundation

// `display`: list, probe, apply and reset a display's transfer table.
@MainActor
extension D65CLI {
    static func runDisplay(_ arguments: [String]) {
        #if os(macOS)
        guard let subcommand = arguments.first else {
            fail("display expects probe, apply or reset")
        }
        let options = parseOptions(arguments)
        let output = MacDisplayOutput(displayID: selectedDisplayID(options))

        switch subcommand {
        case "list":
            for screen in NSScreen.screens {
                let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                    .uint32Value ?? 0
                print("\(id)  \(screen.localizedName)\(id == CGMainDisplayID() ? " (main)" : "")")
            }

        case "probe":
            do {
                let snapshot = try output.probe()
                print("display \(snapshot.displayID)  table entries=\(snapshot.count)")
                let indices: [Int] = [
                    0,
                    snapshot.count / 4,
                    snapshot.count / 2,
                    3 * snapshot.count / 4,
                    snapshot.count - 1,
                ]
                func formatted(_ name: String, _ table: [Double]) -> String {
                    let values = indices.map { String(format: "%.4f", table[$0]) }
                    return "  " + name + ": " + values.joined(separator: "  ")
                }
                print(formatted("R", snapshot.red))
                print(formatted("G", snapshot.green))
                print(formatted("B", snapshot.blue))
                print("  (positions: 0, 25%, 50%, 75%, 100%)")
            } catch {
                fail("probe failed: \(error)")
            }

        case "apply":
            guard let r = options["r"], let g = options["g"], let b = options["b"] else {
                fail("apply needs --r, --g and --b")
            }
            let gains = CorrectionRequest(gains: RGBGains(r: r, g: g, b: b), alpha: options["alpha"] ?? 1).resolved()
            let transaction = TransferTableTransaction(backend: output)
            do {
                try transaction.begin()
                try transaction.setCumulativeGains(gains, gamma: output.gamma)
                print(String(format: "applied  R=%.4f  G=%.4f  B=%.4f", gains.r, gains.g, gains.b))

                let hold = options["hold"] ?? 0
                if hold > 0 {
                    print(String(format: "holding for %.1fs — macOS reverts the table when this process exits", hold))
                    Thread.sleep(forTimeInterval: hold)
                    try transaction.restore()
                    print("restored captured display tables")
                } else {
                    print("note: macOS restores the table as soon as this process exits; use --hold to keep it")
                }
                try transaction.restore()
            } catch {
                do { try transaction.restore() }
                catch { fail("display restoration failed: \(error)") }
                fail("apply failed: \(error)")
            }

        case "reset":
            do {
                try output.reset()
                print("restored ColorSync display settings")
            } catch {
                fail("reset failed: \(error)")
            }

        default:
            fail("unknown display subcommand: \(subcommand)")
        }
        #elseif os(Windows)
        WindowsHost.prepare()
        let displays = WindowsDisplayDirectory.online()
        let preferred = WindowsDisplayDirectory.preferred(in: displays)?.id
        if arguments.first == "reset" {
            let options = parseOptions(arguments)
            guard
                let target = options["display-id"] != nil
                ? displays.first(where: { $0.id == selectedDisplayID(options) })
                : displays.first(where: { $0.id == preferred })
            else {
                fail("no such display; see display list")
            }
            let neutral = (0 ..< 256).map { Double($0) / 255 }
            do {
                try WindowsGammaBackend(display: target).restore(
                    DisplayTransferSnapshot(displayID: target.id, red: neutral, green: neutral, blue: neutral),
                )
                print("display \(target.id) (\(target.name)): neutral gamma ramp written")
            } catch { fail("reset failed: \(error)") }
            return
        }
        if arguments.first == "probe" {
            let options = parseOptions(arguments)
            guard
                let target = options["display-id"] != nil
                ? displays.first(where: { $0.id == selectedDisplayID(options) })
                : displays.first(where: { $0.id == preferred })
            else {
                fail("no such display; see display list")
            }
            do {
                let snapshot = try WindowsGammaBackend(display: target).probe()
                print("display \(target.id) (\(target.name))  ramp entries=\(snapshot.count)")
                for (name, table) in [("R", snapshot.red), ("G", snapshot.green), ("B", snapshot.blue)] {
                    print("  \(name): " + [0, 64, 128, 192, 255]
                        .map { String(format: "%.4f", table[$0]) }
                        .joined(separator: "  "))
                }
                print("  (positions: 0, 25%, 50%, 75%, 100%)")
            } catch { fail("probe failed: \(error)") }
            return
        }
        guard arguments.first == "list" else {
            fail("on Windows, display supports list, probe and reset")
        }
        for display in displays {
            let notes = [
                display.isPrimary ? "primary" : nil,
                display.isInternal ? "built-in" : nil,
                display.id == preferred ? "default target" : nil,
            ].compactMap(\.self)
            print("\(display.id)  \(display.name)  \(display.width)×\(display.height) @ \(Int(display.refreshRate)) Hz"
                + (notes.isEmpty ? "" : "  (" + notes.joined(separator: ", ") + ")"))
        }
        #else
        fail("display commands need macOS or Windows")
        #endif
    }
}
