import SwiftUI

/// Page 2: the phone comes face-down onto the outline; its sensor edge is the bright mark.
struct PlaceFigure: View {
    let active: Bool

    var body: some View {
        FigureCanvas(active: active) { context, size, time, ink in
            let iso = Iso(size: size, scale: 1.3, centre: CGPoint(x: 200, y: 262))
            let screen = { (a: Double, b: Double, depth: Double) in iso.p(a, -6 + depth * 8, b) }
            Plate(ring: roundedRing(-96, 34, 96, 150, r: 8), inset: roundedRing(-90, 40, 90, 144, r: 5), map: screen)
                .draw(context, ink, bright: false)
            // The outline: a dashed guide painted on the screen, behind the phone.
            let outline = polygon(roundedRing(-17, 56, 17, 128, r: 7).map { screen($0.0, $0.1, 1) }, closed: true)
            context.stroke(outline, with: .color(ink.mid), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
            // The phone approaches, then rests on the glass (a discrete change: the 700 ms ease).
            let cycle = time.truncatingRemainder(dividingBy: 4.0)
            let approach = time > 999 ? 1 : LineClock.ease((cycle - 0.6) / LineClock.duration)
            let gap = 70 * (1 - approach) + 2
            let phone = { (a: Double, b: Double, depth: Double) in iso.p(a, 2 + gap + depth * 6, b) }
            let ring = roundedRing(-15, 58, 15, 126, r: 7)
            Plate(ring: ring, inset: roundedRing(-12, 61, 12, 123, r: 5), map: phone).draw(context, ink, bright: false)
            // The sensor sits at the top edge, facing the screen: the one bright mark.
            let sensor = polygon([phone(-5, 120, 0), phone(5, 120, 0)], closed: false)
            context.stroke(sensor, with: .color(ink.high), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }
    }
}
