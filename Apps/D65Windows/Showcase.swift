#if os(Windows)
import D65Calibration
import D65Core
import D65Desktop
import D65Display
import Foundation

/// Screenshot mode: `D65Windows.exe --showcase <prepare|connect|place|measure|review>` opens the
/// session window in one step, filled with sample state. Like the Mac's showcase it never holds a
/// correction, writes no ramp and doesn't listen on the network; closing the window quits.
enum Showcase {
    static let step: SessionFlow.Step? = {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--showcase"), index + 1 < arguments.count else {
            return nil
        }
        return SessionFlow.Step.allCases.first { $0.title.lowercased() == arguments[index + 1].lowercased() }
    }()

    static let probe = ProbeIdentity(model: "iPhone18,4", build: "23A341")

    @MainActor
    static func fill(_ flow: SessionFlow, step: SessionFlow.Step) {
        switch step {
        case .place:
            flow.showcase(
                step: .place,
                probe: probe,
                placement: PlacementReading(state: .settling, luminance: 141.9, steadyFraction: 0.7),
            )

        case .measure:
            flow.showcase(step: .measure, probe: probe, patchIndex: 4)

        case .review:
            flow.showcase(step: .review, probe: probe, record: sampleRecord(on: flow.selected))

        default:
            flow.showcase(step: step)
        }
    }

    /// A converged session like experiment §13's, on the selected display.
    private static func sampleRecord(on display: DisplayInfo?) -> ExperimentRecord {
        let context = DisplayContext(
            identity: display?.identity ?? "sample",
            name: display?.name ?? "Display",
            displayID: display?.id ?? 1,
            width: display?.width ?? 3_840,
            height: display?.height ?? 2_160,
            refreshRate: display?.refreshRate ?? 60,
        )
        var record = ExperimentRecord(
            startedAt: Date(),
            softwareRevision: "showcase",
            configuration: .init(mode: .calibrate),
            display: context,
            probe: probe,
        )
        record.outcome = .converged
        record.gamma = 2.11
        record.baselineDeltaE = 4.18
        record.bestDeltaE = 1.69
        record.bestGains = RGBGains(r: 0.984, g: 1, b: 0.931)
        return record
    }
}
#endif
