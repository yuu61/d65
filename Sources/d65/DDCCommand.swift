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

// `ddc`: probe, capabilities, gain and writability over DDC/CI.
@MainActor
extension D65CLI {
    static func runDDC(_ arguments: [String]) {
        #if os(macOS)
        runMacDDC(arguments)
        #elseif os(Windows)
        runWindowsDDC(arguments)
        #else
        fail("ddc commands need macOS or Windows")
        #endif
    }

    #if os(macOS)
    /// Opens the selected display's DDC/CI endpoint first, so an unknown subcommand fails only after that.
    private static func runMacDDC(_ arguments: [String]) {
        guard let subcommand = arguments.first else {
            fail("ddc expects probe, capabilities, gain or writable")
        }
        let selection = parseOptions(arguments)
        let display = selectedDDCDisplay(selection)

        switch subcommand {
        case "probe":
            printDDCProbe(display)

        case "capabilities":
            printDDCCapabilities(display)

        case "writable":
            testDDCWritability(display)

        case "gain":
            writeDDCGains(arguments, to: display)

        default:
            fail("unknown ddc subcommand: \(subcommand)")
        }
    }

    /// The DDC/CI endpoint of the display named by --display-id, or of the preferred display.
    private static func selectedDDCDisplay(_ selection: [String: Double]) -> DDCDisplay {
        // DDC only exists on external displays, so default to the first external one rather than the main display.
        let displayID = selection["display-id"] != nil ? selectedDisplayID(selection)
            : DisplayDirectory.preferred(in: DisplayDirectory.online())?.id ?? CGMainDisplayID()
        if CGDisplayIsAsleep(displayID) != 0 {
            print("note: display \(displayID) is asleep; its DDC/CI controller won't answer until it wakes")
        }
        guard let display = DDCDisplay.matching(displayID: displayID) else {
            fail("no unique DDC endpoint for the selected display; use display list and --display-id")
        }
        return display
    }

    /// One line of `ddc probe`: the code, its name, the value read and how long the read took.
    private static func describeVCP(_ vcp: UInt8, on display: DDCDisplay) -> String {
        let label = String(format: "0x%02X %@", vcp, MCCS.name(of: vcp)).padding(
            toLength: 34,
            withPad: " ",
            startingAt: 0,
        )
        guard let value = display.read(vcp) else {
            return label + "no reply"
        }
        let time = String(format: "%4.0f ms", display.statistics.lastDuration * 1_000)
        let preset = vcp == MCCS.colorPreset ? MCCS.presetName(value.current).map { "  (\($0))" } ?? "" : ""
        return label + String(format: "%5d / %-5d  ", value.current, value.maximum) + time + preset
    }

    /// The endpoint's exchange statistics so far.
    private static func exchangeSummary(_ display: DDCDisplay) -> String {
        let stats = display.statistics
        return String(
            format: "%d exchanges, %d retries, %d failed, longest %.0f ms",
            stats.exchanges,
            stats.retries,
            stats.failures,
            stats.longestDuration * 1_000,
        )
    }

    private static func printDDCProbe(_ display: DDCDisplay) {
        for vcp in [
            MCCS.luminance,
            MCCS.contrast,
            MCCS.colorPreset,
            DDCDisplay.redGain,
            DDCDisplay.greenGain,
            DDCDisplay.blueGain,
            MCCS.inputSource,
            MCCS.displayMode,
            MCCS.vcpVersion,
        ] {
            print(describeVCP(vcp, on: display))
        }
        print(exchangeSummary(display))
    }

    private static func printDDCCapabilities(_ display: DDCDisplay) {
        guard let raw = display.readCapabilitiesString() else {
            print("no capabilities string (the monitor did not answer, or answered invalid chunks)")
            print(exchangeSummary(display))
            return
        }
        print("raw: \(raw)")
        guard let capabilities = MCCSCapabilities(raw) else {
            print("could not parse the string")
            return
        }
        print(
            "model \(capabilities.model ?? "?")  type \(capabilities.type ?? "?")  "
                + "MCCS \(capabilities.mccsVersion ?? "?")",
        )
        for code in capabilities.vcp.keys.sorted() {
            let values = capabilities.values(for: code).map { list in
                "  values " + list.map { value in
                    code == MCCS
                        .colorPreset ?
                        (MCCS.presetName(value).map { String(format: "%02X=%@", value, $0) } ?? String(
                            format: "%02X",
                            value,
                        ))
                        : String(format: "%02X", value)
                }
                .joined(separator: " ")
            } ?? ""
            let caution = MCCS.disruptive.contains(code) ? "  [never written automatically]" : ""
            print(String(format: "  0x%02X %@", code, MCCS.name(of: code)) + values + caution)
        }
        print(exchangeSummary(display))
    }

    /// Nudges red gain by one, reads it back and restores it, to tell a writable monitor from one that ignores writes.
    private static func testDDCWritability(_ display: DDCDisplay) {
        guard let original = display.read(DDCDisplay.redGain)?.current else {
            fail("could not read red gain")
        }
        let probeValue = original > 0 ? original - 1 : original + 1
        _ = display.write(DDCDisplay.redGain, value: probeValue)
        usleep(300_000)
        let after = display.read(DDCDisplay.redGain)?.current
        _ = display.write(DDCDisplay.redGain, value: original)
        usleep(200_000)
        let restored = display.read(DDCDisplay.redGain)?.current
        if after == probeValue {
            print(
                "writable: red \(original) -> \(probeValue) accepted, "
                    + "restored to \(restored.map(String.init) ?? "?")",
            )
        } else {
            print(
                "read-only: wrote \(probeValue), read back \(after.map(String.init) ?? "nil"); "
                    + "value ignored by the monitor",
            )
        }
    }

    private static func writeDDCGains(_ arguments: [String], to display: DDCDisplay) {
        struct Channel {
            let name: String
            let vcp: UInt8
            let requested: Double?
        }
        let options = parseOptions(arguments)
        let channels = [
            Channel(name: "red", vcp: DDCDisplay.redGain, requested: options["r"]),
            Channel(name: "green", vcp: DDCDisplay.greenGain, requested: options["g"]),
            Channel(name: "blue", vcp: DDCDisplay.blueGain, requested: options["b"]),
        ]
        for channel in channels {
            guard let requested = channel.requested else {
                continue
            }
            let value = UInt16(max(0, min(100, requested.rounded())))
            let before = display.read(channel.vcp)?.current
            let acknowledged = display.write(channel.vcp, value: value)
            usleep(250_000)
            let after = display.read(channel.vcp)?.current
            let beforeText = before.map(String.init) ?? "nil"
            let afterText = after.map(String.init) ?? "nil"
            print(
                "\(channel.name) \(beforeText) -> \(value)  ack=\(acknowledged ? "yes" : "no")  "
                    + "readback=\(afterText)",
            )
            if after != value {
                print("  note: the monitor did not accept the write (common; many panels are read-only)")
            }
        }
    }

    #elseif os(Windows)
    /// Opens the selected monitor first, so an unknown or missing subcommand fails only after that.
    private static func runWindowsDDC(_ arguments: [String]) {
        let selection = parseOptions(arguments)
        let monitor = selectedDDCMonitor(selection)
        switch arguments.first {
        case "probe":
            printDDCProbe(monitor)

        case "capabilities":
            printDDCCapabilities(monitor)

        default:
            fail("on Windows, ddc supports probe and capabilities")
        }
    }

    /// The DDC/CI monitor of the display named by --display-id, or of the preferred display.
    private static func selectedDDCMonitor(_ selection: [String: Double]) -> WindowsMonitorControl {
        let displays = WindowsDisplayDirectory.online()
        guard
            let target = selection["display-id"] != nil
            ? displays.first(where: { $0.id == selectedDisplayID(selection) })
            : WindowsDisplayDirectory.preferred(in: displays)
        else {
            fail("no such display; see display list")
        }
        guard let monitor = WindowsMonitorControl(display: target) else {
            fail("Windows reports no DDC/CI monitor for \(target.name)")
        }
        return monitor
    }

    private static func printDDCProbe(_ monitor: WindowsMonitorControl) {
        for vcp in [
            MCCS.luminance,
            MCCS.contrast,
            MCCS.colorPreset,
            DDCDisplay.redGain,
            DDCDisplay.greenGain,
            DDCDisplay.blueGain,
            MCCS.inputSource,
            MCCS.displayMode,
            MCCS.vcpVersion,
        ] {
            let label = String(format: "0x%02X %@", vcp, MCCS.name(of: vcp)).padding(
                toLength: 34,
                withPad: " ",
                startingAt: 0,
            )
            let started = Date()
            guard let value = monitor.read(vcp) else {
                print(label + "no reply")
                continue
            }
            let preset = vcp == MCCS.colorPreset ? MCCS.presetName(value.current).map { "  (\($0))" } ?? "" : ""
            print(label + String(
                format: "%5d / %-5d  %4.0f ms",
                value.current,
                value.maximum,
                Date().timeIntervalSince(started) * 1_000,
            ) + preset)
        }
    }

    private static func printDDCCapabilities(_ monitor: WindowsMonitorControl) {
        guard let raw = monitor.readCapabilitiesString() else {
            fail("no capabilities string")
        }
        print("raw: \(raw)")
        guard let capabilities = MCCSCapabilities(raw) else {
            print("could not parse the string")
            return
        }
        print(
            "model \(capabilities.model ?? "?")  type \(capabilities.type ?? "?")  "
                + "MCCS \(capabilities.mccsVersion ?? "?")",
        )
        for code in capabilities.vcp.keys.sorted() {
            let caution = MCCS.disruptive.contains(code) ? "  [never written automatically]" : ""
            print(String(format: "  0x%02X %@", code, MCCS.name(of: code)) + caution)
        }
    }
    #endif
}
