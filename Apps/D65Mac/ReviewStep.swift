import D65Calibration
import D65Core
import D65Desktop
import SwiftUI

/// The before value and an after value that counts down as the Review trajectory draws.
private struct CountingFigure: View {
    let label: String
    let before: Double
    let after: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text(Format.deltaE(before) + " →").foregroundStyle(.secondary)
                CountingText(value: after)
            }
            .font(.title3.weight(.semibold))
            .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

private struct Figure: View {
    let label: String
    let before: String?
    let after: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                if let before {
                    Text(after == nil ? before : before + " →").foregroundStyle(after == nil ? .primary : .secondary)
                }
                if let after {
                    Text(after)
                }
            }
            .font(.title3.weight(.semibold))
            .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

struct ReviewStep: View {
    @ObservedObject var model: SessionModel

    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The trajectory draws and the ΔE counts down together, once, when Review appears.
    @State private var reveal = 0.0

    var body: some View {
        if let summary = model.summary, let record = model.record {
            Banner(tone: summary.toneKind, title: summary.title, detail: model.flow.reviewDetail ?? summary.detail)
            if let saveError = model.saveError {
                Banner(tone: .warning, title: "The session record couldn’t be saved", detail: saveError)
            }
            let trajectory = record.whiteTrajectory
            if !trajectory.isEmpty, summary.tone != .critical {
                HStack(alignment: .top, spacing: 14) {
                    ChromaticityPlot(points: trajectory, metric: record.configuration.metric, reveal: reveal)
                        .frame(width: 220, height: 220)
                        .onAppear {
                            guard !reduceMotion else {
                                reveal = 1
                                return
                            }
                            // One 700 ms ease per pass, so each measured step reads as its own move.
                            withAnimation(.timingCurve(
                                0.32,
                                0.72,
                                0,
                                1,
                                duration: 0.7 * Double(max(trajectory.count - 1, 1)),
                            )) { reveal = 1 }
                        }
                    figures(record, trajectory: trajectory)
                }
            }
            if let suggestion = summary.suggestion {
                Guide(suggestion)
            }
            DisclosureGroup("Details") {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
                    resultRows(record)
                    targetRows(record)
                    ForEach(record.metricReports ?? [], id: \.metric) { report in
                        GridRow {
                            Text(report.metric.label).foregroundStyle(.secondary)
                            Text(String(format: "%.2f → %.2f", report.baseline, report.best))
                        }
                    }
                    recordRow(record)
                }
                .font(.caption)
                .monospacedDigit()
                .textSelection(.enabled)
                .padding(.top, 4)
            }
            .font(.callout)
            Color.clear
                .frame(height: 0)
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onAppear { focused = summary.canKeep }
                .onKeyPress(.space, phases: [.down, .up]) { press in
                    guard summary.canKeep else {
                        return .ignored
                    }
                    model.comparing = press.phase == .down
                    return .handled
                }
        }
    }

    /// The figures beside the trajectory: white error, white point and brightness, before and after.
    private func figures(_ record: ExperimentRecord, trajectory: [Chromaticity]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            errorFigure(record)
            Figure(
                label: "White (approx.)",
                before: Format.cct(trajectory.first?.correlatedColorTemperature()),
                after: trajectory.count > 1 ? Format
                    .cct(bestChromaticity(record)?.correlatedColorTemperature()) : nil,
            )
            if let gains = record.bestGains, !gains.isIdentity {
                Figure(
                    label: "Brightness",
                    before: nil,
                    after: String(format: "%+.0f %%", (gains.luminanceScale - 1) * 100),
                )
            }
            Text("""
            Measured in this session with the phone in place. \
            Absolute kelvin from this sensor is approximate.
            """)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// The white error, counting down with the trajectory when a correction was found.
    @ViewBuilder
    private func errorFigure(_ record: ExperimentRecord) -> some View {
        if
            let before = record.baselineDeltaE, let best = record.bestDeltaE,
            record.bestGains?.isIdentity == false
        {
            CountingFigure(
                label: errorLabel(record),
                before: before,
                after: before + (best - before) * reveal,
            )
        } else {
            Figure(
                label: errorLabel(record),
                before: Format.deltaE(record.baselineDeltaE),
                after: record.bestGains?.isIdentity == false ? Format.deltaE(record.bestDeltaE) : nil,
            )
        }
    }

    /// Details rows for what the session found and how it ended.
    @ViewBuilder
    private func resultRows(_ record: ExperimentRecord) -> some View {
        if let gains = record.bestGains {
            GridRow {
                Text("Gains").foregroundStyle(.secondary)
                Text(String(format: "R %.3f  G %.3f  B %.3f", gains.r, gains.g, gains.b))
            }
        }
        GridRow {
            Text("Gamma (fitted)").foregroundStyle(.secondary)
            Text(String(format: "%.2f", record.gamma))
        }
        GridRow {
            Text("Outcome").foregroundStyle(.secondary)
            Text("\(record.outcome.rawValue) — \(record.terminationReason)")
        }
    }

    /// Details rows for what the white was measured against: metric, observer and target.
    @ViewBuilder
    private func targetRows(_ record: ExperimentRecord) -> some View {
        GridRow {
            Text("Metric").foregroundStyle(.secondary)
            Text(record.whiteErrorMetric)
        }
        GridRow {
            Text("Observer").foregroundStyle(.secondary)
            Text((record.observer ?? .cie1931TwoDegree).rawValue)
        }
        if let viewer = record.viewerObserver, let target = record.whiteTarget {
            GridRow {
                Text("Target").foregroundStyle(.secondary)
                Text(String(
                    format: "D65 for %@ = x %.5f y %.5f measured (%@)",
                    viewer.rawValue,
                    target.x,
                    target.y,
                    record.primarySpectraSource ?? "spectra",
                ))
            }
        }
    }

    /// The Details row that reveals the session's record file in Finder.
    private func recordRow(_ record: ExperimentRecord) -> some View {
        GridRow {
            Text("Record").foregroundStyle(.secondary)
            Button(record.id.uuidString.prefix(8) + "….json") {
                let file = model.agent
                    .recordDirectory
                    .appendingPathComponent(record.id.uuidString + ".json")
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }.buttonStyle(.link)
        }
    }

    private func bestChromaticity(_ record: ExperimentRecord) -> Chromaticity? {
        record.passes.min { $0.deltaE < $1.deltaE }?.measured.chromaticity
    }

    /// The white-error figure's caption: the metric, and the viewer's observer when the target had one.
    private func errorLabel(_ record: ExperimentRecord) -> String {
        "\(record.configuration.metric.label) to D65\(record.viewerObserver.map { " (\($0.rawValue))" } ?? "")"
    }
}
