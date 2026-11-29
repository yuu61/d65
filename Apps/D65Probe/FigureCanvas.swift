import SwiftUI

/// One clock per figure page: runs only while the page is shown and something moves.
struct FigureCanvas: View {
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
