import D65Calibration
import D65Core
import D65Desktop
import D65Display
import SwiftUI

// MARK: Components

private struct StepBar: View {
    let current: SessionModel.Step

    var body: some View {
        HStack(spacing: 14) {
            ForEach(SessionModel.Step.allCases, id: \.rawValue) { step in
                HStack(spacing: 5) {
                    ZStack {
                        Circle()
                            .fill(step.rawValue <= current.rawValue ? Color.primary
                                .opacity(step == current ? 1 : 0.45) : .clear)
                        Circle().strokeBorder(step.rawValue <= current.rawValue ? Color.clear : Theme.rule)
                        if step.rawValue < current.rawValue {
                            Image(systemName: "checkmark")
                                .font(.system(
                                    size: 8,
                                    weight: .bold,
                                ))
                                .foregroundStyle(Theme.surface)
                        } else {
                            Text("\(step.rawValue + 1)")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(step == current ? Theme.surface : .secondary)
                        }
                    }
                    .frame(width: 16, height: 16)
                    Text(step.title)
                        .font(.caption.weight(step == current ? .semibold : .regular))
                        .foregroundStyle(step == current ? .primary : .secondary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(current.rawValue + 1) of 5, \(current.title)")
    }
}

struct PatchStrip: View {
    let current: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(CalibrationPatch.sequence.enumerated()), id: \.offset) { index, patch in
                RoundedRectangle(cornerRadius: 3)
                    .fill(index < current ? Color(.sRGB, red: patch.red, green: patch.green, blue: patch.blue) : Color
                        .clear)
                    .scaleEffect(index < current ? 1 : 0.82)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(
                        index == current ? Color.primary : Theme.rule,
                        lineWidth: index == current ? 2 : 1,
                    ))
                    .aspectRatio(1, contentMode: .fit)
                    .help(patch.name)
            }
        }
        .accessibilityHidden(true)
    }
}

struct Banner: View {
    let tone: ToneKind
    let title: String
    var detail: String?

    private var icon: String {
        switch tone {
        case .success:
            "checkmark.circle.fill"

        case .partial:
            "circle.lefthalf.filled"

        case .info:
            "info.circle.fill"

        case .warning:
            "exclamationmark.triangle.fill"

        case .critical:
            "exclamationmark.octagon.fill"
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // The title says in words what the icon and its colour show.
            Image(systemName: icon).foregroundStyle(Theme.tone(tone)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(Theme.tone(tone))
                if let detail {
                    Text(detail).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Theme.tone(tone).opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}

struct Guide: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(.secondary).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    init(_ text: String) {
        self.text = text
    }
}

private struct Hint: View {
    let text: String

    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
        Spacer()
    }

    init(_ text: String) {
        self.text = text
    }
}

struct SessionView: View {
    @ObservedObject var model: SessionModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            StepBar(current: model.step).animation(Motion.change(reduceMotion), value: model.step)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let notice = model.notice {
                        Banner(tone: .warning, title: notice).transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    // Each step arrives from the side it advances toward.
                    VStack(alignment: .leading, spacing: 14) { content }
                        .id(model.step)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 18)), removal: .opacity))
                }
                .animation(Motion.change(reduceMotion), value: model.step)
                .animation(Motion.change(reduceMotion), value: model.notice)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            Divider()
            footer.padding(.horizontal, 16).padding(.vertical, 12)
        }
        .frame(width: 540)
        .frame(minHeight: 440)
        .background(Theme.surface)
        .tint(Theme.accent)
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .prepare:
            PrepareStep(model: model)

        case .connect:
            ConnectStep(model: model)

        case .place:
            PlaceStep(model: model)

        case .measure:
            MeasureStep(model: model)

        case .review:
            ReviewStep(model: model)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            switch model.step {
            case .prepare:
                Hint("Built-in displays are listed but not suggested")
                Button("Cancel") { model.close() }.keyboardShortcut(.cancelAction)
                Button("Continue") { model.continueFromPrepare() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.selected == nil || model.whiteTarget == nil)

            case .connect:
                Hint("Connects on its own when the app opens")
                Button("Back") { model.back() }.keyboardShortcut(.cancelAction)

            case .place:
                Hint(model.placement.alignment?
                    .blocksColourSampling == true ? "Finish depth alignment on the iPhone" :
                    "Return starts now · Esc goes back")
                Button("Back") { model.back() }.keyboardShortcut(.cancelAction)
                Button("Start Now") { model.startNow() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.placement.alignment?.blocksColourSampling == true)

            case .measure:
                Hint("Esc cancels and restores the display")
                Button("Cancel") { model.back() }.keyboardShortcut(.cancelAction)

            case .review:
                reviewButtons
            }
        }
        .controlSize(.large)
    }

    /// Review's footer: reset after a critical result, keep or discard a correction, or close.
    @ViewBuilder private var reviewButtons: some View {
        if model.summary?.tone == .critical {
            Spacer()
            Button("Reset Display Colours") {
                model.agent.resetDisplayColours()
                model.discard()
            }
            .keyboardShortcut(.defaultAction)
        } else if model.summary?.canKeep == true {
            Hint("Hold Space to see the original")
            Button("Discard") { model.discard() }.keyboardShortcut(.cancelAction)
            Button("Keep Correction") { model.keep() }.keyboardShortcut(.defaultAction)
        } else {
            Spacer()
            if model.summary?.canRetry == true {
                Button("Try Again") { model.tryAgain() }
            }
            Button("Done") { model.discard() }.keyboardShortcut(.defaultAction)
        }
    }
}

extension SessionSummary {
    var toneKind: ToneKind {
        switch tone {
        case .success:
            .success

        case .partial:
            .partial

        case .info:
            .info

        case .warning:
            .warning

        case .critical:
            .critical
        }
    }
}
