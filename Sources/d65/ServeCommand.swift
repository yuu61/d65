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

#if os(macOS) || os(Windows)
/// What `serve` reads from its arguments before it prepares the window system, already checked.
private struct ServeOptions {
    let port: UInt16
    /// The display named by --display-id, nil when none was given.
    let displayID: UInt32?
    let apply: Bool
}

/// Prints the calibration service's events for `serve` and drives the session from them: placement
/// begins when a probe connects, and the run starts when the phone settles on the outline or when
/// Space is pressed during placement.
@MainActor
private final class ServeConsole {
    private let server: CalibrationService
    private let displayID: UInt32
    private let config: CalibrationConfiguration
    private let directory: URL
    private var lastPlacement: PlacementState?
    private var lastAlignment: String?

    init(server: CalibrationService, displayID: UInt32, config: CalibrationConfiguration, directory: URL) {
        self.server = server
        self.displayID = displayID
        self.config = config
        self.directory = directory
    }

    func handle(_ event: SessionEvent) {
        switch event {
        case .listening:
            print(
                "advertising _d65._tcp; target display \(displayID); "
                    + "waiting for a protocol-v\(Link.protocolVersion) probe",
            )

        case let .listenerFailed(text), let .probeRejected(text), let .runFailed(text):
            print(text)

        case let .probeConnected(identity):
            print("probe \(identity.model) (\(identity.build)) connected — place it on the outline")
            server.beginPlacement(displayID: displayID)

        case .probeDisconnected:
            print("probe disconnected")

        case let .placement(reading):
            trackPlacement(reading)

        case .startRequested:
            startIfPlacing()

        case .cancelRequested:
            print("cancelled from the overlay")

        case let .progress(progress):
            printProgress(progress)

        case let .finished(record, saveError):
            printFinished(record, saveError: saveError)
        }
    }

    /// Prints the alignment and the placement state when they change, and starts the run once the phone has settled.
    private func trackPlacement(_ reading: PlacementReading) {
        if let text = reading.alignment?.summary, text != lastAlignment {
            print(text)
            lastAlignment = text
        }
        if reading.state != lastPlacement {
            print("placement: \(reading.state.rawValue)")
            lastPlacement = reading.state
        }
        if reading.state == .settled {
            server.run(configuration: config, displayID: displayID)
        }
    }

    /// Space on the overlay starts the run before the phone has settled, but only during placement.
    private func startIfPlacing() {
        if server.isPlacing {
            server.run(configuration: config, displayID: displayID)
        }
    }

    private func printProgress(_ progress: CalibrationProgress) {
        if case let .patch(index, count, patch) = progress {
            print("  \(index + 1)/\(count) \(patch.name)")
        }
    }

    private func printFinished(_ record: ExperimentRecord, saveError: String?) {
        print(record.consoleSummary)
        if let saveError {
            print("RECORD NOT SAVED: \(saveError)")
        } else {
            print("record: \(directory.appendingPathComponent(record.id.uuidString + ".json").path)")
        }
        print("reconnect the probe to run another session")
    }
}
#endif

// `serve`: the probe host on this platform, from the command line.
@MainActor
extension D65CLI {
    static func runServe(_ arguments: [String]) {
        #if os(macOS) || os(Windows)
        printLineByLine()
        let options = serveOptions(arguments)
        prepareWindowSystem()

        do {
            let config = serveConfiguration(arguments)
            printWhiteTarget(config)
            let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("local/experiments", isDirectory: true)
            let revision = gitRevision()
            #if os(macOS)
            let server = try CalibrationService(
                port: options.port,
                recordDirectory: directory,
                softwareRevision: revision,
            )
            let displayID = options.displayID
                ?? DisplayDirectory.preferred(in: DisplayDirectory.online())?.id ?? CGMainDisplayID()
            #else
            let server = CalibrationService.windows(
                recordDirectory: directory,
                softwareRevision: revision,
                port: options.port,
            )
            guard
                let displayID = options.displayID
                ?? WindowsDisplayDirectory.preferred(in: WindowsDisplayDirectory.online())?.id
            else {
                fail("no active display found")
            }
            #endif
            let console = ServeConsole(server: server, displayID: displayID, config: config, directory: directory)
            server.onEvent = { event in
                console.handle(event)
            }
            server.start()
            print("apply to display: \(options.apply ? "yes" : "no")")
            runUntilInterrupted(server)
        } catch {
            fail("serve failed: \(error)")
        }
        #else
        fail("serve needs macOS or Windows")
        #endif
    }

    #if os(macOS) || os(Windows)
    /// Makes each printed line go out at once, even when standard output is a pipe.
    private static func printLineByLine() {
        #if os(Windows)
        setvbuf(stdout, nil, _IONBF, 0) // the Windows CRT has no line buffering
        #else
        setvbuf(stdout, nil, _IOLBF, 0)
        #endif
    }

    /// On macOS an accessory app (no Dock icon or menu bar) that can still show the patch window; on Windows,
    /// per-monitor DPI awareness before any window is created.
    private static func prepareWindowSystem() {
        #if os(macOS)
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        #else
        WindowsHost.prepare()
        #endif
    }

    /// Checks --port and --display-id; a bad value fails before the window system is prepared.
    private static func serveOptions(_ arguments: [String]) -> ServeOptions {
        let options = parseOptions(arguments)
        let requestedPort = options["port"] ?? 50_515
        guard
            requestedPort.isFinite, requestedPort.rounded() == requestedPort,
            requestedPort >= 1, requestedPort <= 65_535
        else {
            fail("port must be 1...65535")
        }
        if let id = options["display-id"], !id.isFinite || id.rounded() != id || id < 0 || id > Double(UInt32.max) {
            fail("invalid display ID")
        }
        return ServeOptions(
            port: UInt16(requestedPort),
            displayID: options["display-id"].map { UInt32($0) },
            apply: arguments.contains("--apply"),
        )
    }

    /// The calibration or test mode, the white-error metric, and the viewer's observer with the display's spectra.
    private static func serveConfiguration(_ arguments: [String]) -> CalibrationConfiguration {
        let flags: [(String, CalibrationMode)] = [
            ("--apply", .calibrate),
            ("--ddc-test", .ddcTest),
            ("--gamma-test", .gammaTest),
            (
                "--brightness-test",
                .brightnessTest
            ),
            ("--effect-test", .effectTest),
        ]
        let selected = flags.filter { arguments.contains($0.0) }
        guard selected.count <= 1 else {
            fail("choose only one calibration/test mode")
        }
        var config = CalibrationConfiguration(mode: selected.first?.1 ?? .measureOnly)
        if let index = arguments.firstIndex(of: "--metric") {
            let names = ["ciede2000": WhiteErrorMetric.ciede2000, "cam16-ucs": .cam16ucs]
            guard index + 1 < arguments.count, let metric = names[arguments[index + 1]] else {
                fail("--metric expects ciede2000 or cam16-ucs")
            }
            config.metric = metric
        }
        if let index = arguments.firstIndex(of: "--viewer") {
            guard index + 1 < arguments.count, let viewer = observerNamed(arguments[index + 1]) else {
                fail("--viewer expects cie1931-2, cie2015-2 or cie2015-10")
            }
            config.viewerObserver = viewer
            guard let fileIndex = arguments.firstIndex(of: "--spectra"), fileIndex + 1 < arguments.count else {
                fail("--viewer needs --spectra <file.csv> with the display's primary spectra")
            }
            config.primarySpectra = loadSpectra(arguments[fileIndex + 1])
        }
        return config
    }

    private static func printWhiteTarget(_ config: CalibrationConfiguration) {
        do {
            let target = try config.whiteTarget()
            print(String(
                format: "white target: x=%.5f y=%.5f in the probe's %@%@",
                target.x,
                target.y,
                config.observer.rawValue,
                config.viewerObserver.map { " (D65 for \($0.rawValue))" } ?? "",
            ))
        } catch { fail("no usable white target for this configuration") }
        print("white error: \(config.metric.definition)")
    }

    /// Runs the main loop until Ctrl-C (or SIGTERM on macOS) stops the service and exits.
    private static func runUntilInterrupted(_ server: CalibrationService) {
        // Handle Ctrl-C through the same async restoration path as cancellation.
        #if os(Windows)
        WindowsHost.onInterrupt {
            Task { @MainActor in
                await server.stop()
                exit(0)
            }
        }
        WindowsHost.runMessageLoop()
        #else
        let terminationSignals = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                Task { @MainActor in
                    await server.stop()
                    exit(0)
                }
            }
            source.resume()
            return source
        }
        defer { terminationSignals.forEach { $0.cancel() } }
        RunLoop.main.run()
        #endif
    }
    #endif
}
