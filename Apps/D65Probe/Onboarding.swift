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

// MARK: The guide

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
            skipBar

            pager

            PageDots(count: pages.count, current: page).padding(.bottom, 20)
            nextButton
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

    /// Skip, on every page but the last.
    private var skipBar: some View {
        HStack {
            Spacer()
            if page < pages.count - 1 {
                Button("Skip") { onFinish() }.foregroundStyle(.secondary)
            }
        }
        .frame(height: 44)
        .padding(.horizontal, 24)
    }

    /// The pages, one swipe apart: each a figure over its title and text.
    private var pager: some View {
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
    }

    /// Next, or Get Started on the last page.
    private var nextButton: some View {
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
