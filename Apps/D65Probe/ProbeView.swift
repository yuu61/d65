import D65Core
import D65Measurement
import D65ProbeSupport
import SwiftUI

/// Connect, place, measure, then review on the Mac. Shown only while the screen faces the user.
private struct StepStrip: View {
    @Namespace private var marker
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let current: Int

    private let titles = ["Connect", "Place", "Measure", "Review on Mac"]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(titles.indices, id: \.self) { index in
                VStack(spacing: 6) {
                    Circle()
                        .fill(index <= current ? Color.primary : Color.clear)
                        .overlay(Circle().strokeBorder(
                            index <= current ? Color.clear : Color.secondary.opacity(0.5),
                            lineWidth: 1.5,
                        ))
                        .frame(width: 9, height: 9)
                        .background {
                            if index == current {
                                Circle()
                                    .strokeBorder(Color.primary.opacity(0.35), lineWidth: 1)
                                    .frame(width: 19, height: 19)
                                    .matchedGeometryEffect(id: "current", in: marker)
                            }
                        }
                    Text(titles[index])
                        .font(.caption2.weight(index == current ? .semibold : .regular))
                        .foregroundStyle(index == current ? .primary : .secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .animation(Motion.change(reduceMotion), value: current)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(current + 1) of 4, \(titles[current])")
    }
}

/// The optional TrueDepth approach guide: distance and tilt before contact, never during sampling.
private struct ApproachGuide: View {
    @ObservedObject var model: ProbeModel

    let dimmed: Bool

    var body: some View {
        VStack(spacing: 8) {
            if let reading = model.alignmentReading {
                Text(reading.summary).font(.callout.monospacedDigit())
            }
            if model.alignmentReading?.blocksColourSampling == true {
                Button("Turn off depth camera") { model.finishAlignment() }
                    .buttonStyle(.bordered)
                    .disabled(model.alignmentReading?.status == .stopping || model.alignmentReading?
                        .status == .cooldown)
            } else {
                Button("Guide my approach") { model.startAlignment() }.buttonStyle(.bordered)
            }
        }
        .foregroundStyle(dimmed ? Color(white: 0.28) : .secondary)
    }
}

private struct Message<Actions: View>: View {
    let mark: ProbeMark.Mode
    let title: String
    let text: String
    var busy = false
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            StatusMark(mode: mark).frame(width: 64, height: 64)
            Text(title).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
            Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if busy {
                ProgressView()
            }
            actions
        }
        .accessibilityElement(children: .combine)
    }
}

/// Barely visible: the screen is at 1 % brightness and pressed against the monitor.
private struct DimMessage: View {
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.headline)
            Text(text).font(.caption).monospacedDigit()
        }
        .foregroundStyle(Color(white: 0.22))
        .accessibilityElement(children: .combine)
    }
}

/// ΔE before → after, the after value counting down from the before value when it appears.
private struct ResultCount: View {
    private struct Counting: View, Animatable {
        var value: Double

        var animatableData: Double {
            get { value } set { value = newValue }
        }

        var body: some View {
            Text(String(format: "%.1f", value))
        }
    }

    @State private var shown: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let before: Double, after: Double

    var body: some View {
        HStack(spacing: 10) {
            Text(String(format: "%.1f", before)).foregroundStyle(.secondary)
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            Counting(value: shown ?? before)
        }
        .font(.system(size: 34, weight: .semibold).monospacedDigit())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: "ΔE from %.1f to %.1f", before, after))
        .onAppear { withAnimation(Motion.change(reduceMotion).map { $0.delay(0.25) }) { shown = after } }
    }
}

struct ProbeView: View {
    @ObservedObject var model: ProbeModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// While sampling, the screen faces the monitor at 1 % brightness: render (almost) nothing.
    private var faceDown: Bool {
        switch model.phase {
        case .placing, .measuring:
            true

        default:
            false
        }
    }

    private var background: Color {
        faceDown ? .black : Color(.systemBackground)
    }

    private var phaseKey: String {
        switch model.phase {
        case .noSensor:
            "noSensor"

        case .searching:
            "searching"

        case .localNetworkOff:
            "localNetworkOff"

        case .ready:
            "ready"

        case .placing:
            "placing"

        case .measuring:
            "measuring"

        case .result:
            "result"

        case .refused:
            "refused"

        case .failed:
            "failed"

        case .cancelled:
            "cancelled"

        case .measurementComplete:
            "measurementComplete"
        }
    }

    /// Where the session is: 0 connect, 1 place, 2 measure, 3 review on the Mac.
    private var step: Int {
        switch model.phase {
        case .noSensor, .searching, .localNetworkOff, .refused:
            0

        case .ready:
            1

        case .placing, .measuring:
            2

        case .result, .cancelled, .measurementComplete, .failed:
            3
        }
    }

    private var tapPromise: String {
        model.hapticStrength == .off ? "" : " You’ll feel a tap when measuring starts."
    }

    var body: some View {
        ZStack {
            background.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                Spacer(minLength: 24)
                // A new state arrives with the discrete-change ease; progress inside a state doesn't re-run it.
                content.frame(maxWidth: 340)
                    .padding(.horizontal, 28)
                    .id(phaseKey)
                    // The old screen clears quickly so two messages never read on top of each other.
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 12)),
                        removal: .opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.18)),
                    ))
                Spacer(minLength: 24)
                if !faceDown {
                    StepStrip(current: step).padding(.horizontal, 28)
                    if model.isSimulated {
                        simulatedWarning.padding(.top, 14)
                    }
                }
            }
            .padding(.bottom, 16)
        }
        .animation(Motion.change(reduceMotion), value: phaseKey)
        .tint(ProbeTheme.accent)
        .sheet(isPresented: $model.showingSettings) { ProbeSettings(model: model) }
        .fullScreenCover(isPresented: $model.showingGuide) {
            OnboardingView(startPage: model.guideStartPage, autoAdvance: model.autoAdvance) { model.finishGuide() }
        }
    }

    private var header: some View {
        HStack {
            Text("D65 Probe").font(.headline).foregroundStyle(faceDown ? Color(white: 0.2) : .secondary)
            Spacer()
            if !faceDown {
                Button { model.showingSettings = true } label: {
                    Image(systemName: "gearshape").font(.title3)
                }
                .accessibilityLabel("Settings")
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .noSensor:
            Message(
                mark: .critical,
                title: "No light sensor in this build",
                text: "D65 Probe needs a sensor source. The private ambient-light reader lives in local/ " +
                    "and is compiled in only on your own machine.",
                busy: false,
            )

        case .searching:
            Message(
                mark: .neutral,
                title: "Looking for your Mac…",
                text: "On the Mac, choose Calibrate Display… in the D65 menu. Both devices need the same Wi-Fi.",
                busy: true,
            )

        case let .localNetworkOff(text):
            Message(
                mark: .critical,
                title: "Local Network is off",
                text: text + " Turn it on so the probe can find your Mac.",
            ) {
                Button("Open Settings") {
                    if let settings = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(settings)
                    }
                }
                .buttonStyle(.borderedProminent)
            }

        case .ready:
            Message(
                mark: .held,
                title: "Connected",
                text: "When the Mac shows an outline, press the front of this phone flat inside it, top edge up, " +
                    "and let go of any pressure." + tapPromise,
            ) {
                if model.approachGuide {
                    ApproachGuide(model: model, dimmed: false)
                }
            }

        case .placing:
            VStack(spacing: 16) {
                DimMessage(title: "Face-down on the outline", text: "Hold still")
                if model.approachGuide {
                    ApproachGuide(model: model, dimmed: true)
                }
            }

        case let .measuring(phase, fraction):
            DimMessage(title: "Measuring \(phase)", text: fraction.map { "\(Int($0 * 100)) %" } ?? "Keep still")

        case let .result(verdict, before, after):
            Message(
                mark: verdict == .rejected ? .stale : .held,
                title: title(for: verdict),
                text: verdict == .improved
                    ? "Review it on your Mac, then keep or discard it."
                    : verdict == .confirmed ? "Your display was already close to D65." :
                    "See your Mac for the reason.",
            ) {
                if verdict == .improved {
                    ResultCount(before: before, after: after)
                    Text("ΔE00 to D65").font(.caption).foregroundStyle(.secondary)
                }
                Button("Done") { model.dismissResult() }.buttonStyle(.bordered).padding(.top, 4)
            }

        case .cancelled:
            Message(
                mark: .neutral,
                title: "Session cancelled",
                text: "Nothing was kept. Start again on your Mac when you’re ready.",
            ) {
                Button("Done") { model.dismissResult() }.buttonStyle(.bordered)
            }

        case .measurementComplete:
            Message(
                mark: .neutral,
                title: "Measurement complete",
                text: "The readings are on your Mac. The display was restored.",
            ) {
                Button("Done") { model.dismissResult() }.buttonStyle(.bordered)
            }

        case let .refused(text):
            Message(mark: .critical, title: "The Mac refused this probe", text: text, busy: false)

        case let .failed(text):
            Message(mark: .stale, title: "Session stopped", text: text) {
                Button("Done") { model.dismissResult() }.buttonStyle(.bordered)
            }
        }
    }

    private var simulatedWarning: some View {
        Label("Simulated sensor: not a real measurement", systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(ProbeTheme.warn)
    }

    private func title(for verdict: CalibrationVerdict) -> String {
        switch verdict {
        case .improved:
            "Measured and corrected"

        case .confirmed:
            "Already good"

        case .rejected:
            "No change"
        }
    }
}

extension Message where Actions == EmptyView {
    init(mark: ProbeMark.Mode, title: String, text: String, busy: Bool) {
        self.init(mark: mark, title: title, text: text, busy: busy) { EmptyView() }
    }
}
