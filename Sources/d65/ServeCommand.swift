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

// `serve`: the probe host on this platform, from the command line.
@MainActor
extension D65CLI {
    static func runServe(_ arguments: [String]) {
        #if os(macOS) || os(Windows)
        #if os(Windows)
        setvbuf(stdout, nil, _IONBF, 0) // the Windows CRT has no line buffering
        #else
        setvbuf(stdout, nil, _IOLBF, 0)
        #endif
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
        let port = UInt16(requestedPort)
        let apply = arguments.contains("--apply")

        #if os(macOS)
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        #else
        WindowsHost.prepare()
        #endif

        do {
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
            let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("local/experiments", isDirectory: true)
            let revision = gitRevision()
            #if os(macOS)
            let server = try CalibrationService(port: port, recordDirectory: directory, softwareRevision: revision)
            let displayID = options["display-id"].map { UInt32($0) }
                ?? DisplayDirectory.preferred(in: DisplayDirectory.online())?.id ?? CGMainDisplayID()
            #else
            let server = CalibrationService.windows(recordDirectory: directory, softwareRevision: revision, port: port)
            guard
                let displayID = options["display-id"].map({ UInt32($0) })
                ?? WindowsDisplayDirectory.preferred(in: WindowsDisplayDirectory.online())?.id
            else {
                fail("no active display found")
            }
            #endif
            var lastPlacement: PlacementState?
            var lastAlignment: String?
            server.onEvent = { event in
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

                case .startRequested:
                    if server.isPlacing {
                        server.run(configuration: config, displayID: displayID)
                    }

                case .cancelRequested:
                    print("cancelled from the overlay")

                case let .progress(progress):
                    if case let .patch(index, count, patch) = progress {
                        print("  \(index + 1)/\(count) \(patch.name)")
                    }

                case let .finished(record, saveError):
                    print(record.consoleSummary)
                    if let saveError {
                        print("RECORD NOT SAVED: \(saveError)")
                    } else {
                        print("record: \(directory.appendingPathComponent(record.id.uuidString + ".json").path)")
                    }
                    print("reconnect the probe to run another session")
                }
            }
            server.start()
            print("apply to display: \(apply ? "yes" : "no")")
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
        } catch {
            fail("serve failed: \(error)")
        }
        #else
        fail("serve needs macOS or Windows")
        #endif
    }
}
