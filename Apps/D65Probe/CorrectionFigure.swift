import SwiftUI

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
