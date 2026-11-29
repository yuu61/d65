import SwiftUI

// First-run guide. The figures follow the icon's own parts: the ring, the held dot and the locus arc,
// drawn as line figures after hairline's rules (github.com/lucasmarkes/hairline): strokes only, one
// bright highlight, plates opaque in the ground colour and painted back to front, a composed rest
// pose, stagger by distance, a 700 ms ease for discrete changes and a spring for a following finger,
// no words inside a figure, and nothing running while a page is offscreen or Reduce Motion is on.

// MARK: Tokens

/// Hairline's grey scale, plus the icon's locus colours. Bright is the only highlight.
struct LineInk {
    let scheme: ColorScheme

    var high: Color {
        scheme == .dark ? Color(white: 0.95) : Color(white: 0.08)
    }

    var edge: Color {
        scheme == .dark ? Color(white: 0.62) : Color(white: 0.38)
    }

    var mid: Color {
        scheme == .dark ? Color(white: 0.42) : Color(white: 0.6)
    }

    var low: Color {
        scheme == .dark ? Color(white: 0.26) : Color(white: 0.8)
    }

    var plate: Color {
        Color(.systemBackground)
    }

    var cool: Color {
        scheme == .dark ? Color(red: 0.47, green: 0.64, blue: 0.96) : Color(
            red: 0.36,
            green: 0.53,
            blue: 0.88,
        )
    }

    var neutral: Color {
        scheme == .dark ? Color(white: 0.45) : Color(white: 0.7)
    }

    var warm: Color {
        scheme == .dark ? Color(red: 0.97, green: 0.69, blue: 0.40) : Color(
            red: 0.93,
            green: 0.60,
            blue: 0.29,
        )
    }
}

/// Hairline's two clocks.
enum LineClock {
    static let duration = 0.7

    /// A discrete change: 700 ms on (.32, .72, 0, 1).
    static func ease(_ fraction: Double) -> Double {
        let clamped = min(max(fraction, 0), 1)
        // Solve the cubic Bézier for x = clamped, then return y.
        var u = clamped
        for _ in 0 ..< 8 {
            let x = 3 * (1 - u) * (1 - u) * u * 0.32 + 3 * (1 - u) * u * u * 0 + u * u * u - clamped
            let dx = 3 * (1 - u) * (1 - u) * 0.32 + 6 * (1 - u) * u * (0 - 0.32) + 3 * u * u * (1 - 0)
            if abs(dx) < 1e-6 {
                break
            }
            u = min(max(u - x / dx, 0), 1)
        }
        return 3 * (1 - u) * (1 - u) * u * 0.72 + 3 * (1 - u) * u * u * 1 + u * u * u
    }
}

/// A continuous input follows a spring: k 100, c 18, m 1.
struct LineSpring {
    var x: Double, v = 0.0, target: Double

    var settled: Bool {
        abs(target - x) < 0.0005 && abs(v) < 0.001
    }

    init(_ value: Double) {
        x = value
        target = value
    }

    mutating func step(_ elapsed: Double) {
        let timeStep = min(elapsed, 1.0 / 30)
        let a = 100 * (target - x) - 18 * v
        v += a * timeStep
        x += v * timeStep
    }
}

// MARK: Projection

/// The 2:1 isometric view (azimuth 45°, elevation ratio .5) on a 400 × 320 frame.
struct Iso {
    var scale: CGFloat, origin: CGPoint

    init(size: CGSize, scale: CGFloat, centre: CGPoint) {
        let fit = min(size.width / 400, size.height / 320)
        self.scale = scale * fit
        origin = CGPoint(x: size.width / 2 + (centre.x - 200) * fit, y: size.height / 2 + (centre.y - 160) * fit)
    }

    func p(_ x: Double, _ y: Double, _ z: Double) -> CGPoint {
        CGPoint(
            x: origin.x + CGFloat((x - y) * 0.7071) * scale,
            y: origin.y + CGFloat((x + y) * 0.3536 - z) * scale,
        )
    }
}

/// A rounded rectangle's outline in local plane coordinates (a, b), from (minA, minB) to (maxA, maxB).
/// Each corner is an arc of six segments.
func roundedRing(
    _ minA: Double,
    _ minB: Double,
    _ maxA: Double,
    _ maxB: Double,
    r radius: Double,
) -> [(Double, Double)] {
    let steps = 6
    let r = min(radius, (maxA - minA) / 2, (maxB - minB) / 2)
    let corners = [
        (maxA - r, minB + r, -90.0),
        (maxA - r, maxB - r, 0.0),
        (minA + r, maxB - r, 90.0),
        (minA + r, minB + r, 180.0),
    ]
    var points: [(Double, Double)] = []
    for (centreA, centreB, start) in corners {
        for step in 0 ... steps {
            let angle = (start + 90 * Double(step) / Double(steps)) * .pi / 180
            points.append((centreA + r * cos(angle), centreB + r * sin(angle)))
        }
    }
    return points
}

/// Monotone-chain convex hull, for a plate's silhouette.
func hull(_ points: [CGPoint]) -> [CGPoint] {
    let sorted = points.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
    func cross(
        _ origin: CGPoint,
        _ a: CGPoint,
        _ b: CGPoint,
    ) -> CGFloat {
        (a.x - origin.x) * (b.y - origin.y) - (a.y - origin.y) * (b.x - origin.x)
    }
    var lower: [CGPoint] = [], upper: [CGPoint] = []
    for point in sorted {
        while
            lower.count >= 2,
            cross(lower[lower.count - 2], lower[lower.count - 1], point) <= 0
        {
            lower.removeLast()
        }
        lower.append(point)
    }
    for point in sorted
        .reversed()
    {
        while
            upper.count >= 2,
            cross(upper[upper.count - 2], upper[upper.count - 1], point) <= 0
        {
            upper.removeLast()
        }
        upper.append(point)
    }
    return Array(lower.dropLast() + upper.dropLast())
}

func polygon(_ points: [CGPoint], closed: Bool) -> Path {
    var path = Path()
    guard let first = points.first else {
        return path
    }
    path.move(to: first)
    for point in points.dropFirst() {
        path.addLine(to: point)
    }
    if closed {
        path.closeSubpath()
    }
    return path
}

/// A thin solid: silhouette (the hull of its two faces) and one dim crease inset on the facing face.
struct Plate {
    let silhouette: Path, crease: Path, face: Path

    /// `map(a, b, d)` places a plane point at depth d (0 = back face, 1 = front face).
    init(ring: [(Double, Double)], inset: [(Double, Double)], map: (Double, Double, Double) -> CGPoint) {
        let back = ring.map { map($0.0, $0.1, 0) }, front = ring.map { map($0.0, $0.1, 1) }
        silhouette = polygon(hull(back + front), closed: true)
        face = polygon(front, closed: true)
        crease = polygon(inset.map { map($0.0, $0.1, 1) }, closed: true)
    }

    func draw(_ context: GraphicsContext, _ ink: LineInk, bright: Bool) {
        context.fill(silhouette, with: .color(ink.plate))
        context.stroke(
            silhouette,
            with: .color(bright ? ink.high : ink.edge),
            style: StrokeStyle(lineWidth: 1.4, lineJoin: .round),
        )
        context.stroke(crease, with: .color(ink.low), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
    }
}

// MARK: Figures

/// One clock per figure page: runs only while the page is shown and something moves.
private struct FigureCanvas: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()

    let active: Bool
    let draw: (inout GraphicsContext, CGSize, Double, LineInk) -> Void

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !active || reduceMotion)) { timeline in
            Canvas { context, size in
                // Under Reduce Motion every figure holds its composed rest pose.
                let time = reduceMotion ? 1_000 : timeline.date.timeIntervalSince(start)
                draw(&context, size, time, LineInk(scheme: scheme))
            }
        }
        .aspectRatio(5.0 / 4.0, contentMode: .fit)
        .onChange(of: active) { _, now in
            if now {
                start = Date()
            }
        }
        .accessibilityHidden(true)
    }
}

/// The ring and the held dot on the screen of a display, with the locus arc behind them.
/// `held` 0…1 moves the dot along the arc onto the centre; when it arrives the ring turns bright.
private func drawMark(
    _ context: GraphicsContext,
    ink: LineInk,
    centre: (Double, Double),
    radius: Double,
    held: Double,
    onPlane map: @escaping (Double, Double) -> CGPoint,
) {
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
            drawMark(context, ink: ink, centre: (0, 92), radius: 34, held: time > 999 ? 1 : held) { a, b in
                screen(a, b, 1)
            }
        }
    }
}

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

/// Page 4: the correction. Drag to move the white along the locus; let go and it springs back to D65.
struct CorrectionFigure: View {
    @State private var spring = LineSpring(0)
    @State private var dragging = false
    @State private var lastFrame = Date()

    let active: Bool

    var body: some View {
        GeometryReader { geometry in
            FigureCanvas(active: active) { context, size, time, ink in
                let autoplay = time > 999 ? 1 : LineClock
                    .ease((time.truncatingRemainder(dividingBy: 3.6) - 1.0) / LineClock.duration)
                let held = dragging || spring.x != 0 ? 1 - min(max(spring.x, 0), 1) : autoplay
                drawFrontMark(context, ink: ink, size: size, held: held, fill: 0.36)
            }
            .onChange(of: dragging) { _, _ in lastFrame = Date() }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    dragging = true
                    // Distance from the centre, along the screen, sets how far from D65 the white is.
                    let dx = Double((value.location.x - geometry.size.width / 2) / (geometry.size.width / 3))
                    spring.target = min(max(abs(dx), 0), 1)
                    stepSpring()
                }
                .onEnded { _ in
                    dragging = false
                    spring.target = 0
                    settle()
                })
        }
        .aspectRatio(5.0 / 4.0, contentMode: .fit)
    }

    private func stepSpring() {
        let now = Date()
        spring.step(now.timeIntervalSince(lastFrame))
        lastFrame = now
    }

    /// Let the spring land after the finger lifts; stops when it has settled.
    private func settle() {
        Task { @MainActor in
            lastFrame = Date()
            while !spring.settled, !dragging {
                try? await Task.sleep(for: .milliseconds(16))
                stepSpring()
            }
            if !dragging {
                spring = LineSpring(0)
            }
        }
    }
}

/// Page 5: the icon's mark, whole and held.
struct ReadyFigure: View {
    let active: Bool

    var body: some View {
        FigureCanvas(active: active) { context, size, _, ink in
            drawFrontMark(context, ink: ink, size: size, held: 1, fill: 0.36)
        }
    }
}

/// Hairline-style dots: one bright, the rest dim.
private struct PageDots: View {
    let count: Int, current: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0 ..< count, id: \.self) { index in
                Circle().fill(index == current ? Color.primary : Color.secondary.opacity(0.35)).frame(
                    width: 7,
                    height: 7,
                )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(current + 1) of \(count)")
    }
}

// MARK: The guide

struct OnboardingView: View {
    private struct Page {
        let title: String
        let text: String
    }

    @State private var page: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var onFinish: () -> Void
    var autoAdvance: Double?

    private let pages = [
        Page(
            title: "Bring your display’s white to D65",
            text: "D65 measures the white of a monitor on your Mac and corrects it, a little at a time, " +
                "until it matches daylight white.",
        ),
        Page(
            title: "Your iPhone is the sensor",
            text: "Its light sensor sits at the top edge, on the screen side. " +
                "You’ll press that side flat onto an outline on the monitor.",
        ),
        Page(
            title: "Twelve patches, about 40 seconds",
            text: "The Mac shows each colour while the phone reads it. " +
                "Keep the phone still; its own screen goes dark so it doesn’t add light.",
        ),
        Page(
            title: "Corrected toward D65, on your Mac",
            text: "The Mac moves the white along the colour-temperature curve and checks the result. " +
                "You keep it or discard it there.",
        ),
        Page(
            title: "Ready when your Mac is",
            text: "Open D65 on your Mac and choose Calibrate Display. " +
                "Allow Local Network when asked, so the two can find each other.",
        ),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                if page < pages.count - 1 {
                    Button("Skip") { onFinish() }.foregroundStyle(.secondary)
                }
            }
            .frame(height: 44)
            .padding(.horizontal, 24)

            TabView(selection: $page) {
                ForEach(pages.indices, id: \.self) { index in
                    VStack(spacing: 28) {
                        figure(index)
                            .frame(maxWidth: 360)
                            .padding(.horizontal, 12)
                        VStack(spacing: 10) {
                            Text(pages[index].title).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                            Text(pages[index].text)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 32)
                        .accessibilityElement(children: .combine)
                    }
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .animation(reduceMotion ? nil : .timingCurve(0.32, 0.72, 0, 1, duration: 0.7), value: page)
            .sensoryFeedback(.selection, trigger: page)

            PageDots(count: pages.count, current: page).padding(.bottom, 20)
            Button {
                if page < pages.count - 1 {
                    page += 1
                } else {
                    onFinish()
                }
            } label: {
                Text(page < pages.count - 1 ? "Next" : "Get Started").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .padding(.horizontal, 32)
            .padding(.bottom, 24)
        }
        .tint(ProbeTheme.accent)
        .task(id: page) {
            guard let autoAdvance else {
                return
            }
            try? await Task.sleep(for: .seconds(autoAdvance))
            guard !Task.isCancelled else {
                return
            }
            if page < pages.count - 1 {
                page += 1
            } else {
                onFinish()
            }
        }
    }

    init(startPage: Int, autoAdvance: Double?, onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        self.autoAdvance = autoAdvance
        _page = State(initialValue: startPage)
    }

    @ViewBuilder
    private func figure(_ index: Int) -> some View {
        switch index {
        case 0:
            DisplayFigure(active: page == 0)

        case 1:
            PlaceFigure(active: page == 1)

        case 2:
            PatchesFigure(active: page == 2)

        case 3:
            CorrectionFigure(active: page == 3)

        default:
            ReadyFigure(active: page == 4)
        }
    }
}
