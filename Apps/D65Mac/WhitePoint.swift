import D65Calibration
import D65Core
import SwiftUI

/// The product's mark: a ring with a dot. Held = filled centred dot, stale = hollow dot,
/// uncorrected = small dot. Drawn, so it stays legible at 16 pt.
struct WhitePointGlyph: View {
    enum Mode { case held, stale, paused, uncorrected, critical }

    /// Dot size and fill interpolate, so a correction being kept visibly fills the dot.
    private struct GlyphShape: View, Animatable {
        var dot: Double, fill: Double
        let mode: Mode

        var animatableData: AnimatablePair<Double, Double> {
            get { AnimatablePair(dot, fill) }
            set {
                dot = newValue.first
                fill = newValue.second
            }
        }

        var body: some View {
            Canvas { context, canvas in
                let r = min(canvas.width, canvas.height) / 2 - 1.5
                let centre = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
                let ring = Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: r * 2, height: r * 2))
                context.stroke(ring, with: .color(mode == .critical ? Theme.critical : .secondary), lineWidth: 1.5)
                let dotRadius = r * dot
                let rect = CGRect(
                    x: centre.x - dotRadius,
                    y: centre.y - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2,
                )
                let colour: Color = switch mode {
                case .held:
                    .primary

                case .stale:
                    Theme.warn

                case .critical:
                    Theme.critical

                case .paused, .uncorrected:
                    .secondary
                }
                context.fill(Path(ellipseIn: rect), with: .color(colour.opacity(mode == .uncorrected ? 0.6 : fill)))
                if fill < 1, mode != .uncorrected {
                    context.stroke(Path(ellipseIn: rect), with: .color(colour), lineWidth: mode == .paused ? 1.2 : 1.5)
                }
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let mode: Mode
    var size: CGFloat = 22

    var body: some View {
        GlyphShape(
            dot: mode == .uncorrected ? 0.27 : 0.42,
            fill: mode == .held || mode == .critical ? 1 : 0,
            mode: mode,
        )
        .frame(width: size, height: size)
        .animation(Motion.change(reduceMotion), value: mode)
        .accessibilityHidden(true)
    }
}

/// CIE 1931 xy close-up around D65: Planckian locus, ΔE00 2 and 5 contours (the engine's Y = 1 metric),
/// and this session's white, one dot per pass.
struct ChromaticityPlot: View, Animatable {
    /// Places an xy chromaticity on the canvas: `scale` points per unit from (`minX`, `minY`), y up.
    private struct PlotMapping {
        let minX: Double
        let minY: Double
        let scale: Double
        let height: Double

        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: (x - minX) * scale, y: height - (y - minY) * scale)
        }
    }

    static let D65 = Chromaticity.d65

    private static var contours: [String: [Chromaticity]] = [:]

    let points: [Chromaticity]
    /// Rings and the spoken summary use the session's own metric.
    var metric: WhiteErrorMetric = .ciede2000
    /// 0…1: how much of the trajectory is drawn. Animating it shows the white travelling toward D65.
    var reveal: Double = 1

    var animatableData: Double {
        get { reveal } set { reveal = newValue }
    }

    private var accessibilityText: String {
        guard let first = points.first, let last = points.last else {
            return "Chromaticity plot around D65"
        }
        let before = Format.deltaE(Self.error(first, metric: metric))
        let after = Format.deltaE(Self.error(last, metric: metric))
        return "White moved from \(metric.label) \(before) to \(after) in \(points.count - 1) passes"
    }

    var body: some View {
        let d65 = Self.D65
        return Canvas { context, size in
            let span = max(0.012, (points.map { max(abs($0.x - d65.x), abs($0.y - d65.y)) }.max() ?? 0) * 2.6)
            let minX = d65.x - span / 2, minY = d65.y - span / 2
            let scale = min(size.width, size.height) / span
            let plot = PlotMapping(minX: minX, minY: minY, scale: scale, height: size.height)
            context.stroke(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.rule))
            drawLocus(in: context, size: size, plot: plot)
            drawContours(in: context, plot: plot)
            drawTarget(in: context, at: plot.point(d65.x, d65.y))
            guard !points.isEmpty else {
                return
            }
            drawTrajectory(in: context, plot: plot)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(accessibilityText)
    }

    static func error(_ white: Chromaticity, metric: WhiteErrorMetric) -> Double {
        metric.whiteError(white.xyz())
    }

    /// Kim et al. cubic spline approximation of the Planckian locus, 4000–25000 K.
    static func planck(_ kelvin: Double) -> Chromaticity {
        let x = -3.0258469e9 / pow(kelvin, 3) + 2.1070379e6 / pow(kelvin, 2) + 0.2226347e3 / kelvin + 0.240390
        return Chromaticity(x: x, y: 3.0817580 * pow(x, 3) - 5.87338670 * x * x + 3.75112997 * x - 0.37001483)
    }

    static func contour(_ limit: Double, metric: WhiteErrorMetric) -> [Chromaticity] {
        let key = "\(metric.rawValue)-\(limit)"
        if let cached = contours[key] {
            return cached
        }
        let ring = stride(from: 0.0, to: 360, by: 5).map { degrees -> Chromaticity in
            let a = degrees * .pi / 180
            var inside = 0.0, outside = 0.03
            for _ in 0 ..< 32 {
                let middle = (inside + outside) / 2
                let trial = Chromaticity(x: D65.x + middle * cos(a), y: D65.y + middle * sin(a))
                error(trial, metric: metric) < limit ? (inside = middle) : (outside = middle)
            }
            return Chromaticity(x: D65.x + inside * cos(a), y: D65.y + inside * sin(a))
        }
        contours[key] = ring
        return ring
    }

    /// The Planckian locus from 4500 to 12000 K, with a labelled tick at 6000 to 7500 K where it fits.
    private func drawLocus(in context: GraphicsContext, size: CGSize, plot: PlotMapping) {
        var locus = Path()
        for (index, kelvin) in stride(from: 4_500.0, through: 12_000, by: 50).enumerated() {
            let blackbody = Self.planck(kelvin)
            if index == 0 {
                locus.move(to: plot.point(blackbody.x, blackbody.y))
            } else {
                locus.addLine(to: plot.point(blackbody.x, blackbody.y))
            }
        }
        context.stroke(locus, with: .color(.secondary), lineWidth: 1)
        for kelvin in [6_000.0, 6_500, 7_000, 7_500] {
            let blackbody = Self.planck(kelvin), tick = plot.point(blackbody.x, blackbody.y)
            guard CGRect(origin: .zero, size: size).insetBy(dx: 12, dy: 10).contains(tick) else {
                continue
            }
            context.fill(
                Path(ellipseIn: CGRect(x: tick.x - 2, y: tick.y - 2, width: 4, height: 4)),
                with: .color(.secondary),
            )
            context.draw(
                Text("\(Int(kelvin)) K").font(.system(size: 9)).foregroundStyle(.secondary),
                at: tick.applying(.init(translationX: 18, y: 9)),
            )
        }
    }

    /// The session metric's 5 (dashed) and 2 (solid) contours around D65.
    private func drawContours(in context: GraphicsContext, plot: PlotMapping) {
        for (limit, dash) in [(5.0, [4.0, 3.0]), (2.0, [])] {
            var ring = Path()
            for (index, point) in Self.contour(limit, metric: metric).enumerated() {
                if index == 0 {
                    ring.move(to: plot.point(point.x, point.y))
                } else {
                    ring.addLine(to: plot.point(point.x, point.y))
                }
            }
            ring.closeSubpath()
            context.stroke(
                ring,
                with: .color(Theme.accent.opacity(0.85)),
                style: StrokeStyle(lineWidth: 1, dash: dash.map { CGFloat($0) }),
            )
        }
    }

    /// D65 itself: an accent dot and its label.
    private func drawTarget(in context: GraphicsContext, at target: CGPoint) {
        context.fill(
            Path(ellipseIn: CGRect(x: target.x - 3, y: target.y - 3, width: 6, height: 6)),
            with: .color(Theme.accent),
        )
        context.draw(
            Text("D65").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.accent),
            at: target.applying(.init(translationX: 16, y: -8)),
        )
    }

    /// The session's white, drawn as far as `reveal`: the trail, a dot per pass it has reached, and a
    /// moving dot at its head while it is still drawing.
    private func drawTrajectory(in context: GraphicsContext, plot: PlotMapping) {
        var trail = Path()
        for (index, white) in points.enumerated() {
            if index == 0 {
                trail.move(to: plot.point(white.x, white.y))
            } else {
                trail.addLine(to: plot.point(white.x, white.y))
            }
        }
        context.stroke(trail.trimmedPath(from: 0, to: reveal), with: .color(.primary), lineWidth: 1.3)
        // Each measured white appears as the trail reaches it; a moving dot marks the white in transit.
        let segments = Double(max(points.count - 1, 1))
        for (index, white) in points.enumerated() where reveal >= Double(index) / segments - 0.001 {
            let dot = plot.point(white.x, white.y), last = index == points.count - 1
            let rect = CGRect(x: dot.x - 3.5, y: dot.y - 3.5, width: 7, height: 7)
            context.fill(Path(ellipseIn: rect), with: .color(last && reveal >= 1 ? .primary : Theme.card))
            context.stroke(Path(ellipseIn: rect), with: .color(.primary), lineWidth: 1.3)
        }
        if reveal < 1, points.count > 1, let head = trail.trimmedPath(from: 0, to: reveal).currentPoint {
            context.fill(
                Path(ellipseIn: CGRect(x: head.x - 3.5, y: head.y - 3.5, width: 7, height: 7)),
                with: .color(.primary),
            )
        }
    }
}

extension ExperimentRecord {
    /// Ambient-subtracted baseline white, then each verified pass.
    var whiteTrajectory: [Chromaticity] {
        let black = measurements.first { $0.request.phase == "black" }?.mean ?? .zero
        let white = measurements.first { $0.request.phase == "white" }?.subtracting(black)
        return ([white].compactMap(\.self) + passes.map(\.measured)).compactMap(\.chromaticity)
    }
}
