import SwiftUI

/// The ring-and-dot mark shared with the Mac.
struct ProbeMark: View {
    enum Mode { case held, stale, neutral, critical }

    let mode: Mode

    var body: some View {
        Canvas { context, size in
            let r = min(size.width, size.height) / 2 - 2
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            let ring = CGRect(x: centre.x - r, y: centre.y - r, width: r * 2, height: r * 2)
            context.stroke(
                Path(ellipseIn: ring),
                with: .color(mode == .critical ? ProbeTheme.warn : .secondary),
                lineWidth: 2.5,
            )
            let dotR = r * 0.4
            let dot = CGRect(x: centre.x - dotR, y: centre.y - dotR, width: dotR * 2, height: dotR * 2)
            switch mode {
            case .held:
                context.fill(Path(ellipseIn: dot), with: .color(.primary))

            case .stale:
                context.stroke(Path(ellipseIn: dot), with: .color(ProbeTheme.warn), lineWidth: 2.5)

            case .critical:
                context.fill(
                    Path(ellipseIn: dot.insetBy(dx: dotR * 0.4, dy: dotR * 0.4)),
                    with: .color(ProbeTheme.warn),
                )

            case .neutral:
                context.fill(
                    Path(ellipseIn: dot.insetBy(dx: dotR * 0.45, dy: dotR * 0.45)),
                    with: .color(.secondary),
                )
            }
        }
        .accessibilityHidden(true)
    }
}

/// The icon's mark as the status: while searching its dot drifts along the locus; when the probe
/// connects or a result is good it settles onto the centre and the ring lights; a stopped session
/// leaves it off-centre. A critical state keeps the plain warning mark.
struct StatusMark: View {
    private struct MarkCanvas: View, Animatable {
        var held: Double
        let ink: LineInk

        var animatableData: Double {
            get { held } set { held = newValue }
        }

        var body: some View {
            Canvas { context, size in drawFrontMark(context, ink: ink, size: size, held: held, fill: 0.42) }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    let mode: ProbeMark.Mode

    var body: some View {
        if mode == .critical {
            ProbeMark(mode: .critical)
        } else {
            // One clock, paused unless searching: an ambient drift only while it means "looking".
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: mode != .neutral || reduceMotion)) { timeline in
                let time = timeline.date.timeIntervalSinceReferenceDate
                MarkCanvas(held: target(at: time), ink: LineInk(scheme: scheme))
                    .animation(Motion.change(reduceMotion), value: mode)
            }
            .accessibilityHidden(true)
        }
    }

    private func target(at time: Double) -> Double {
        switch mode {
        case .held:
            1

        case .stale:
            0.45

        default:
            reduceMotion ? 0.3 : 0.3 + 0.16 * sin(time * 1.1)
        }
    }
}
