import D65Calibration
import D65Desktop
import D65Display
import SwiftUI

struct PlaceStep: View {
    @ObservedObject var model: SessionModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var placementText: String {
        model.flow.placementText
    }

    var body: some View {
        Text("Place the phone on the outline").font(.title2.weight(.semibold))
        Text("""
        Press the front of the iPhone flat against \(model.selected?.name ?? "the display"), inside the outline, \
        top edge up. Measuring starts when the readings settle.
        """)
        .foregroundStyle(.secondary)
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
            GridRow {
                Text("Probe").foregroundStyle(.secondary)
                Text(model.probe.map { "\($0.model) · \($0.build)" } ?? "–")
            }
            GridRow {
                Text("Reading").foregroundStyle(.secondary)
                Text(model.placement.luminance.map { String(format: "Y %.1f", $0) } ?? "No reading yet")
            }
        }
        .font(.callout)
        .monospacedDigit()
        if let alignment = model.placement.alignment {
            Text(alignment.summary).font(.callout.monospacedDigit())
            Text(alignment.blocksColourSampling
                ? "Depth alignment is advisory. Finish it on the iPhone before measuring."
                : "Depth camera off; finish placement by contact.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: model.placement.steadyFraction)
                .animation(Motion.follow(reduceMotion), value: model.placement.steadyFraction)
                .tint(model.placement.state == .settled ? Theme.success : .secondary)
            Text(placementText).font(.callout).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
