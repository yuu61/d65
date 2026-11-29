import SwiftUI

/// Page 3: twelve patches; the one being measured lifts and is lit, its neighbours follow by distance.
struct PatchesFigure: View {
    /// A patch's colour in sRGB.
    private struct Swatch {
        let r: Double, g: Double, b: Double
    }

    /// A tile's centre on the ground plane; `sum` orders the tiles from far to near.
    private struct TilePosition {
        let x: Double, y: Double, sum: Double
    }

    private static let colours = [
        Swatch(r: 0, g: 0, b: 0),
        Swatch(r: 1, g: 1, b: 1),
        Swatch(r: 1, g: 0, b: 0),
        Swatch(r: 0, g: 1, b: 0),
        Swatch(r: 0, g: 0, b: 1),
        Swatch(r: 1, g: 1, b: 0),
        Swatch(r: 0, g: 1, b: 1),
        Swatch(r: 1, g: 0, b: 1),
        Swatch(r: 0.2, g: 0.2, b: 0.2),
        Swatch(r: 0.4, g: 0.4, b: 0.4),
        Swatch(r: 0.6, g: 0.6, b: 0.6),
        Swatch(r: 0.8, g: 0.8, b: 0.8),
    ]

    @State private var touched: Int?

    let active: Bool

    var body: some View {
        GeometryReader { geometry in
            FigureCanvas(active: active) { context, size, time, ink in
                Self.draw(context, size: size, time: time, ink: ink, touched: touched)
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in touched = Self.tile(at: value.location, in: geometry.size) }
                .onEnded { _ in touched = nil })
        }
        .aspectRatio(5.0 / 4.0, contentMode: .fit)
    }

    private static func draw(_ context: GraphicsContext, size: CGSize, time: Double, ink: LineInk, touched: Int?) {
        let iso = Iso(size: size, scale: 1.6, centre: CGPoint(x: 200, y: 180))
        let current: Int = touched ?? (time > 999 ? 4 : Int(time / 0.9) % 12)
        let since: Double = touched == nil ? time.truncatingRemainder(dividingBy: 0.9) : 1
        // Four by three tiles on the ground, painted far to near.
        let order: [Int] = (0 ..< 12).sorted { tilePosition($0).sum < tilePosition($1).sum }
        for index in order {
            let position = tilePosition(index)
            let x = position.x, y = position.y
            let distance = Double(abs(index - current))
            // Stagger by distance (45 ms a step); rest is a gentle dune, never flat.
            let progress: Double = LineClock.ease((since - distance * 0.045) / LineClock.duration)
            let lift: Double = (1 - min(distance / 3, 1)) * 12 * progress
            let z: Double = 3 + 1.5 * sin(Double(index) * 1.7) + lift
            let plate = Plate(
                ring: roundedRing(x - 15, y - 15, x + 15, y + 15, r: 5),
                inset: roundedRing(x - 12, y - 12, x + 12, y + 12, r: 4),
            ) { a, b, depth in
                iso.p(a, b, z - 3 + depth * 3)
            }
            plate.draw(context, ink, bright: index == current)
            guard index == current else {
                continue
            }
            let swatch = colours[index]
            context.fill(plate.face, with: .color(Color(.sRGB, red: swatch.r, green: swatch.g, blue: swatch.b)))
            context.stroke(plate.face, with: .color(ink.high), lineWidth: 1.4)
        }
    }

    private static func tilePosition(_ index: Int) -> TilePosition {
        let x = Double(index % 4) * 46 - 69, y = Double(index / 4) * 46 - 46
        return TilePosition(x: x, y: y, sum: x + y)
    }

    /// Hit test against the tiles' rest pose, never the lifted one (no flicker loop).
    private static func tile(at point: CGPoint, in size: CGSize) -> Int {
        let iso = Iso(size: size, scale: 1.6, centre: CGPoint(x: 200, y: 180))
        let nearest = (0 ..< 12).min { a, b in
            func distance(_ index: Int) -> CGFloat {
                let centre = iso.p(Double(index % 4) * 46 - 69, Double(index / 4) * 46 - 46, 3)
                return hypot(centre.x - point.x, centre.y - point.y)
            }
            return distance(a) < distance(b)
        }
        guard let nearest else {
            preconditionFailure("The range of tiles is never empty.")
        }
        return nearest
    }
}
