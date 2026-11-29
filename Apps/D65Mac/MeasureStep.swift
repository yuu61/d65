import D65Calibration
import D65Core
import D65Desktop
import SwiftUI

struct MeasureStep: View {
    @ObservedObject var model: SessionModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var title: String {
        model.flow.measureTitle
    }

    var body: some View {
        Text(title)
            .font(.title2.weight(.semibold))
            .monospacedDigit()
            .contentTransition(.numericText())
            .animation(Motion.change(reduceMotion), value: title)
        PatchStrip(current: model.patchIndex).animation(Motion.change(reduceMotion), value: model.patchIndex)
        if !model.passes.isEmpty || model.verifyingPass != nil {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                GridRow {
                    Text("Pass")
                    Text("White")
                    Text(model.metric.label)
                }.foregroundStyle(.secondary)
                ForEach(model.passes, id: \.number) { pass in
                    GridRow {
                        Text("\(pass.number)")
                        Text(Format.cct(pass.measured.chromaticity?.correlatedColorTemperature()))
                        Text(String(format: "%.2f", pass.deltaE))
                    }
                }
                if let pass = model.verifyingPass {
                    GridRow {
                        Text("\(pass)")
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("measuring white…")
                        }
                        Text("")
                    }
                }
            }
            .font(.callout)
            .monospacedDigit()
            .card()
        }
        Text(model.flow.measureFootnote)
            .font(.callout)
            .foregroundStyle(.secondary)
    }
}
