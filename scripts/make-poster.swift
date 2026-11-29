// Renders the README poster: what D65 does, how a calibration runs, and how the parts connect.
//
//   swift scripts/make-poster.swift        # writes docs/images/poster-{light,dark}.png
//
// Laid out in SwiftUI and rasterised with ImageRenderer at 2×. The icon is the rendered app icon
// (docs/images/icon-*.png from make-icons.swift); every number is from the code's defaults or the
// recorded K27 session (docs/experiments.md §14).
// swiftlint:disable file_length - a script run with `swift <file>` has to be a single file
import AppKit
import SwiftUI

struct Palette {
    let dark: Bool

    var page: Color {
        dark ? Color(white: 0.075) : Color(white: 0.965)
    }

    var card: Color {
        dark ? Color(white: 0.12) : .white
    }

    var rule: Color {
        dark ? Color(white: 0.22) : Color(white: 0.86)
    }

    var ink: Color {
        dark ? Color(white: 0.93) : Color(white: 0.09)
    }

    var ink2: Color {
        dark ? Color(white: 0.68) : Color(white: 0.36)
    }

    var ink3: Color {
        dark ? Color(white: 0.5) : Color(white: 0.55)
    }

    var accent: Color {
        dark ? Color(red: 0.55, green: 0.71, blue: 0.93) : Color(red: 0.12, green: 0.34, blue: 0.66)
    }

    var success: Color {
        dark ? Color(red: 0.42, green: 0.78, blue: 0.56) : Color(red: 0.17, green: 0.48, blue: 0.29)
    }

    var cool: Color {
        dark ? Color(red: 0.47, green: 0.64, blue: 0.96) : Color(red: 0.36, green: 0.53, blue: 0.88)
    }

    var warm: Color {
        dark ? Color(red: 0.97, green: 0.69, blue: 0.40) : Color(red: 0.93, green: 0.60, blue: 0.29)
    }
}

let root = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? FileManager.default.currentDirectoryPath)

struct Step<Visual: View>: View {
    let palette: Palette
    let number: Int
    let title: String
    let text: String
    @ViewBuilder var visual: Visual

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            Text("\(number)")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(palette.page)
                .frame(width: 40, height: 40)
                .background(Circle().fill(palette.ink))
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 22, weight: .bold)).foregroundStyle(palette.ink)
                Text(text)
                    .font(.system(size: 15.5))
                    .foregroundStyle(palette.ink2)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 520, alignment: .leading)
            Spacer(minLength: 0)
            visual.frame(width: 400, height: 120)
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: 14).fill(palette.card))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(palette.rule))
    }
}

struct PlaceVisual: View {
    let palette: Palette

    var body: some View {
        HStack(spacing: 22) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(.white)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.rule))
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(
                        Color(white: 0.4),
                        style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]),
                    )
                    .frame(width: 34, height: 70)
            }
            .frame(width: 170, height: 104)
            VStack(alignment: .leading, spacing: 8) {
                Text("Steady 1.0 of 1.5 s")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.ink2)
                Capsule()
                    .fill(palette.rule)
                    .frame(width: 180, height: 6)
                    .overlay(alignment: .leading) { Capsule().fill(palette.ink2).frame(width: 120, height: 6) }
                Text("Y 141.9 · still")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(palette.ink3)
            }
        }
    }
}

struct PatchesVisual: View {
    /// One patch of the measuring sequence: its name and its sRGB drive.
    struct Patch {
        let name: String
        let red: Double
        let green: Double
        let blue: Double
    }

    let palette: Palette
    let patches = [
        Patch(name: "black", red: 0, green: 0, blue: 0),
        Patch(name: "white", red: 1, green: 1, blue: 1),
        Patch(name: "red", red: 1, green: 0, blue: 0),
        Patch(name: "green", red: 0, green: 1, blue: 0),
        Patch(name: "blue", red: 0, green: 0, blue: 1),
        Patch(name: "yellow", red: 1, green: 1, blue: 0),
        Patch(name: "cyan", red: 0, green: 1, blue: 1),
        Patch(name: "magenta", red: 1, green: 0, blue: 1),
        Patch(name: "20", red: 0.2, green: 0.2, blue: 0.2),
        Patch(name: "40", red: 0.4, green: 0.4, blue: 0.4),
        Patch(name: "60", red: 0.6, green: 0.6, blue: 0.6),
        Patch(name: "80", red: 0.8, green: 0.8, blue: 0.8),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(56), spacing: 8), count: 6), spacing: 8) {
                ForEach(patches.indices, id: \.self) { index in
                    let patch = patches[index]
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color(.sRGB, red: patch.red, green: patch.green, blue: patch.blue))
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(palette.rule))
                        .frame(height: 34)
                }
            }
            HStack(spacing: 18) {
                Text("black → ambient")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.ink3)
                Spacer()
                Text("greys → γ 2.11")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.ink3)
            }
        }
        .frame(width: 384)
    }
}

struct SolveVisual: View {
    let palette: Palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("gains = M⁻¹·D65 ÷ M⁻¹·white")
                .font(.system(size: 17, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.ink)
            Text("R 0.981   G 1.000   B 0.934")
                .font(.system(size: 14, design: .monospaced))
                .foregroundStyle(palette.ink2)
            HStack(spacing: 8) {
                Chip(palette: palette, text: "≤ 2.5: already fine")
                Chip(palette: palette, text: "> 5.0: refuse")
                Chip(palette: palette, text: "> 20 % dimmer: refuse")
            }
        }
    }
}

struct Chip: View {
    let palette: Palette
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(palette.ink2)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(palette.page))
            .overlay(Capsule().strokeBorder(palette.rule))
    }
}

/// ΔE00 before and after the recorded pass, against the target line.
struct PassesVisual: View {
    /// One bar of the chart: the pass's name, its ΔE00 and the bar's colour.
    struct Row {
        let label: String
        let deltaE: Double
        let colour: Color
    }

    let palette: Palette

    var body: some View {
        Canvas { context, size in
            // Values sit in their own right-hand column so they never cross the target line.
            let left: CGFloat = 70, right: CGFloat = 60, bottom = size.height - 18, top: CGFloat = 8, maxE = 5.0
            func x(_ deltaE: Double) -> CGFloat {
                left + CGFloat(deltaE / maxE) * (size.width - left - right)
            }
            let rows = [
                Row(label: "start", deltaE: 4.18, colour: palette.ink3),
                Row(label: "pass 1", deltaE: 1.69, colour: palette.success),
            ]
            let rowHeight = (bottom - top) / CGFloat(rows.count)
            for (index, row) in rows.enumerated() {
                let y = top + CGFloat(index) * rowHeight + rowHeight * 0.22
                let bar = CGRect(x: left, y: y, width: x(row.deltaE) - left, height: rowHeight * 0.5)
                context.fill(Path(roundedRect: bar, cornerRadius: 4), with: .color(row.colour))
                context.draw(
                    Text(row.label).font(.system(size: 13, weight: .medium)).foregroundStyle(palette.ink2),
                    at: CGPoint(x: left - 10, y: bar.midY),
                    anchor: .trailing,
                )
                context.draw(
                    Text(String(format: "%.2f", row.deltaE))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.ink),
                    at: CGPoint(x: size.width, y: bar.midY),
                    anchor: .trailing,
                )
            }
            drawTarget(in: context, atX: x(2), top: top, bottom: bottom)
        }
    }

    /// The dashed target line at ΔE00 2, from `top` to `bottom`, labelled under it.
    func drawTarget(in context: GraphicsContext, atX targetX: CGFloat, top: CGFloat, bottom: CGFloat) {
        var target = Path()
        target.move(to: CGPoint(x: targetX, y: top))
        target.addLine(to: CGPoint(x: targetX, y: bottom))
        context.stroke(target, with: .color(palette.accent), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        context.draw(
            Text("target ΔE00 2").font(.system(size: 12, weight: .medium)).foregroundStyle(palette.accent),
            at: CGPoint(x: targetX, y: bottom + 10),
            anchor: .center,
        )
    }
}

struct KeepVisual: View {
    let palette: Palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().strokeBorder(palette.ink2, lineWidth: 2).frame(width: 26, height: 26)
                    Circle().fill(palette.ink).frame(width: 10, height: 10)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("K27").font(.system(size: 15, weight: .bold)).foregroundStyle(palette.ink)
                    Text("Corrected · ΔE00 1.7").font(.system(size: 13)).foregroundStyle(palette.ink2)
                }
                Spacer()
                Capsule()
                    .fill(palette.accent)
                    .frame(width: 40, height: 22)
                    .overlay(alignment: .trailing) { Circle().fill(.white).frame(width: 18, height: 18).padding(2) }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(palette.page))
            Text("guard: contrast 50 · preset 6500 K · mode 0")
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(palette.ink3)
        }
        .frame(width: 360)
    }
}

struct Device: View {
    let palette: Palette
    let symbol: String
    let title: String
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 17, weight: .bold)).foregroundStyle(palette.ink)
            }
            ForEach(lines, id: \.self) { line in
                Text(line).font(.system(size: 14)).foregroundStyle(palette.ink2)
            }
        }
        .padding(18)
        .frame(width: 300, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(palette.card))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(palette.rule))
    }
}

struct Arrow: View {
    let palette: Palette
    let label: String

    var body: some View {
        VStack(spacing: 6) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.ink3)
                .multilineTextAlignment(.center)
            Image(systemName: "arrow.right")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.ink3)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }
}

struct Poster: View {
    let palette: Palette

    /// The app icon as make-icons.swift rendered it; there is no poster without it.
    var icon: NSImage {
        let url = root.appendingPathComponent("docs/images/icon-\(palette.dark ? "dark" : "light").png")
        guard let image = NSImage(contentsOf: url) else {
            fatalError("could not read \(url.path); run scripts/make-icons.swift first")
        }
        return image
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            header
            locus
            label("How a calibration runs")
            VStack(spacing: 14) {
                measuringSteps
                correctingSteps
            }
            label("Where each part runs")
            architecture
            footer
        }
        .padding(56)
        .frame(width: 1_200)
        .background(palette.page)
    }

    /// Steps 1 and 2: placing the phone and measuring the patches.
    @ViewBuilder var measuringSteps: some View {
        Step(
            palette: palette,
            number: 1,
            title: "Place",
            text: "The phone lies face-down on a life-size outline, its own screen dimmed to 1 %. "
                + "Measuring starts once readings hold within 3 % for 1.5 s and the motion gate reports still.",
        ) { PlaceVisual(palette: palette) }
        Step(
            palette: palette,
            number: 2,
            title: "Measure",
            text: "Twelve full-screen patches, 0.5 s to settle and 2 s of sampling each, "
                + "outliers dropped around the median. "
                + "Black gives the ambient light to subtract; four greys fit the panel’s gamma.",
        ) { PatchesVisual(palette: palette) }
    }

    /// Steps 3 to 5: solving the gains, applying and verifying them, and keeping the result.
    @ViewBuilder var correctingSteps: some View {
        Step(
            palette: palette,
            number: 3,
            title: "Solve",
            text: "The measured white is compared with D65 at equal luminance, "
                + "in CIEDE2000 or CAM16-UCS; both are recorded. "
                + "Gains come from the sRGB matrix, scaled so the brightest channel stays at 1.",
        ) { SolveVisual(palette: palette) }
        Step(
            palette: palette,
            number: 4,
            title: "Apply and verify",
            text: "Each gain scales the display’s gamma table as gain^(1/γ). "
                + "White is measured again; up to three passes run, "
                + "stopping at ΔE00 2 or when a pass improves by less than 0.3.",
        ) { PassesVisual(palette: palette) }
        Step(
            palette: palette,
            number: 5,
            title: "Keep",
            text: "Review shows the result on the real display. "
                + "Keep hands it to the menu-bar agent, which reapplies it when the display returns "
                + "and flags it when contrast, preset or display mode change.",
        ) { KeepVisual(palette: palette) }
    }

    var header: some View {
        HStack(alignment: .center, spacing: 28) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 148, height: 148)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text("D65").font(.system(size: 72, weight: .heavy)).tracking(-1.5).foregroundStyle(palette.ink)
                Text("White-point balance for external displays, measured with an iPhone.")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(palette.ink2)
            }
        }
    }

    /// The icon's arc, carried into the poster as a section rule: cool to warm, neutral at D65.
    var locus: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("""
            It measures a display’s white with the iPhone’s ambient-light sensor, \
            solves three channel gains toward D65, and holds them in the Mac’s gamma table. \
            A quality gate refuses any correction that doesn’t measurably help.
            """)
            .font(.system(size: 19))
            .foregroundStyle(palette.ink)
            .lineSpacing(4)
            .fixedSize(
                horizontal: false,
                vertical: true,
            )
            Capsule()
                .fill(LinearGradient(
                    colors: [palette.cool, Color(white: palette.dark ? 0.45 : 0.7), palette.warm],
                    startPoint: .leading,
                    endPoint: .trailing,
                ))
                .frame(height: 6)
        }
    }

    var architecture: some View {
        HStack(alignment: .center, spacing: 0) {
            Device(
                palette: palette,
                symbol: "iphone",
                title: "iPhone · D65 Probe",
                lines: ["Ambient-light sensor: X, Y, Z", "Motion gate for stillness", "Holds no colour maths"],
            )
            Arrow(palette: palette, label: "XYZ samples\nBonjour, protocol v3")
            Device(
                palette: palette,
                symbol: "macbook",
                title: "Mac · D65",
                lines: [
                    "Patches, solver, quality gate",
                    "A JSON record per session",
                    "Menu-bar agent holds the result",
                ],
            )
            Arrow(palette: palette, label: "gamma table\nDDC/CI reads")
            Device(
                palette: palette,
                symbol: "display",
                title: "External display",
                lines: [
                    "Gains in the transfer table",
                    "Contrast, preset, mode read back",
                    "macOS reverts it when D65 quits",
                ],
            )
        }
    }

    var footer: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("On a HAN K27 with an iPhone Air: ΔE00 4.18 → 1.69 in one pass, γ 2.11, 33 s.")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.ink)
                Text("The sensor is uncalibrated: results show convergence against it, not colorimeter accuracy.")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.ink3)
            }
            Spacer()
            Text("github.com/Tinnci/d65")
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.ink2)
        }
        .padding(.top, 4)
    }

    func label(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 13, weight: .bold, design: .monospaced))
            .tracking(1.5)
            .foregroundStyle(palette.accent)
    }
}

@MainActor
func render(dark: Bool) {
    let renderer = ImageRenderer(content: Poster(palette: Palette(dark: dark)).environment(
        \.colorScheme,
        dark ? .dark : .light,
    ))
    renderer.scale = 2
    guard
        let image = renderer.nsImage, let tiff = image.tiffRepresentation,
        let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    else {
        fatalError("poster did not render")
    }
    let url = root.appendingPathComponent("docs/images/poster-\(dark ? "dark" : "light").png")
    do {
        try png.write(to: url)
    } catch {
        fatalError("could not write \(url.path): \(error)")
    }
    print(url.path, image.size)
}

MainActor.assumeIsolated {
    render(dark: false)
    render(dark: true)
}
