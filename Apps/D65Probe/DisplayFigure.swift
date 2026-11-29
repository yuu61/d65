import SwiftUI

/// Where the mark sits on the screen: its centre in the screen's plane coordinates and the ring's radius.
private struct MarkPlacement {
    let centre: (Double, Double)
    let radius: Double
}

/// The ring and the held dot on the screen of a display, with the locus arc behind them.
/// `held` 0…1 moves the dot along the arc onto the centre; when it arrives the ring turns bright.
private func drawMark(
    _ context: GraphicsContext,
    ink: LineInk,
    at placement: MarkPlacement,
    held: Double,
    onPlane map: @escaping (Double, Double) -> CGPoint,
) {
    let centre = placement.centre, radius = placement.radius
    func ellipse(_ r: Double, _ middle: (Double, Double)) -> Path {
        polygon(
            (0 ..< 64).map { step in
                let a = Double(step) / 64 * 2 * .pi
                return map(middle.0 + r * cos(a), middle.1 + r * sin(a))
            },
            closed: true,
        )
    }
    // The arc: cool at the lower left, warm at the upper right, through the centre.
    let arcPoints = stride(from: -1.35, through: 1.35, by: 0.05).map { along -> (Double, Double) in
        (centre.0 + along * radius * 0.95, centre.1 + along * radius * 0.42 - along * along * radius * 0.12)
    }
    let arc = polygon(arcPoints.map(map), closed: false)
    guard let arcStart = arcPoints.first, let arcEnd = arcPoints.last else {
        preconditionFailure("The arc is sampled over a range that is never empty.")
    }
    let ends = (map(arcStart.0, arcStart.1), map(arcEnd.0, arcEnd.1))
    var behind = context
    // Gaps around the ring and the dot put the arc behind the mark, as in the icon.
    behind.clip(to: Path(CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000))
        .subtracting(ellipse(radius * 1.14, centre).subtracting(ellipse(radius * 0.86, centre)))
        .subtracting(ellipse(radius * 0.48, centre)))
    behind.stroke(
        arc,
        with: .linearGradient(
            Gradient(colors: [ink.cool, ink.neutral, ink.warm]),
            startPoint: ends.0,
            endPoint: ends.1,
        ),
        style: StrokeStyle(lineWidth: 3, lineCap: .round),
    )
    context.stroke(ellipse(radius, centre), with: .color(held >= 0.98 ? ink.high : ink.edge), lineWidth: 3)
    // The dot travels along the arc from the cool side to the centre (offset = 0).
    let offset = -0.85 * (1 - held)
    let dot = (centre.0 + offset * radius * 0.95, centre.1 + offset * radius * 0.42 - offset * offset * radius * 0.12)
    context.fill(ellipse(radius * 0.3, dot), with: .color(held >= 0.98 ? ink.high : ink.edge))
}

/// Page 1: a display, the mark on its screen; the dot settles onto D65.
struct DisplayFigure: View {
    let active: Bool

    var body: some View {
        FigureCanvas(active: active) { context, size, time, ink in
            let iso = Iso(size: size, scale: 1.3, centre: CGPoint(x: 200, y: 262))
            // Back to front: foot, neck, screen, mark.
            Plate(
                ring: roundedRing(-42, -26, 42, 26, r: 10),
                inset: roundedRing(-38, -22, 38, 22, r: 8),
            ) { a, b, depth in
                iso.p(a, b, depth * 4)
            }
            .draw(context, ink, bright: false)
            Plate(ring: roundedRing(-9, 0, 9, 46, r: 4), inset: []) { a, b, depth in iso.p(a, -2 + depth * 4, b) }
                .draw(context, ink, bright: false)
            let screen = { (a: Double, b: Double, depth: Double) in iso.p(a, -6 + depth * 8, b) }
            Plate(ring: roundedRing(-96, 34, 96, 150, r: 8), inset: roundedRing(-90, 40, 90, 144, r: 5), map: screen)
                .draw(context, ink, bright: false)
            let cycle = time.truncatingRemainder(dividingBy: 4.2)
            let held = cycle < 1.2 ? 0 : LineClock.ease((cycle - 1.2) / LineClock.duration)
            let placement = MarkPlacement(centre: (0, 92), radius: 34)
            drawMark(context, ink: ink, at: placement, held: time > 999 ? 1 : held) { a, b in
                screen(a, b, 1)
            }
        }
    }
}
