import SwiftUI

/// Page 5: the icon's mark, whole and held.
struct ReadyFigure: View {
    let active: Bool

    var body: some View {
        FigureCanvas(active: active) { context, size, _, ink in
            drawFrontMark(context, ink: ink, size: size, held: 1, fill: 0.36)
        }
    }
}
