import SwiftUI

/// The icon's mark, face-on and in the icon's proportions (ring 292, width 60, dot 104, gap 22 on a
/// 1024 tile; the arc a quadratic through the centre). `held` moves the dot along the arc from the
/// cool side onto the centre; when it lands the ring takes the bright stroke.
func drawFrontMark(_ context: GraphicsContext, ink: LineInk, size: CGSize, held: Double, fill: Double) {
    let unit = min(size.width, size.height) * fill / 292
    let middle = CGPoint(x: size.width / 2, y: size.height / 2)
    func p(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: middle.x + CGFloat(x) * unit, y: middle.y + CGFloat(y) * unit)
    }
    // The icon's arc, in y-down coordinates relative to the centre.
    let start = (-442.0, 262.0), end = (448.0, 8.0), control = (-3.0, -127.0)
    func arcPoint(_ along: Double) -> CGPoint {
        let u = 1 - along
        return p(
            u * u * start.0 + 2 * u * along * control.0 + along * along * end.0,
            u * u * start.1 + 2 * u * along * control.1 + along * along * end.1,
        )
    }
    var arc = Path()
    arc.move(to: arcPoint(0))
    for step in 1 ... 64 {
        arc.addLine(to: arcPoint(Double(step) / 64))
    }
    func circle(_ r: Double, at centre: CGPoint) -> Path {
        Path(ellipseIn: CGRect(
            x: centre.x - CGFloat(r) * unit,
            y: centre.y - CGFloat(r) * unit,
            width: CGFloat(2 * r) * unit,
            height: CGFloat(2 * r) * unit,
        ))
    }
    let ringR = 292.0, ringW = 60.0, dotR = 104.0, gap = 22.0
    let dotAt = arcPoint(0.5 - 0.32 * (1 - held))
    var behind = context
    let mask = circle(ringR + ringW / 2 + gap, at: middle)
        .subtracting(circle(ringR - ringW / 2 - gap, at: middle))
        .union(circle(dotR + gap, at: dotAt))
    behind.clip(to: Path(CGRect(origin: .zero, size: size)).subtracting(mask))
    behind.stroke(
        arc,
        with: .linearGradient(
            Gradient(stops: [
                .init(color: ink.cool, location: 0),
                .init(color: ink.neutral, location: 0.5),
                .init(color: ink.warm, location: 1),
            ]),
            startPoint: arcPoint(0),
            endPoint: arcPoint(1),
        ),
        style: StrokeStyle(lineWidth: CGFloat(26 * unit), lineCap: .round),
    )
    let lit = held >= 0.98
    context.stroke(circle(ringR, at: middle), with: .color(lit ? ink.high : ink.edge), lineWidth: CGFloat(ringW * unit))
    context.fill(circle(dotR, at: dotAt), with: .color(lit ? ink.high : ink.edge))
}
