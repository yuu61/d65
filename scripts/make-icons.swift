// Renders D65's app icons and colour assets into both asset catalogs, plus the README icon,
// banner (light and dark) and GitHub social preview in docs/images.
//
//   swift scripts/make-icons.swift
//
// The mark is the product's ring-and-dot glyph: a held white point. Behind it runs a short arc of
// the Planckian locus, cool at the lower left and warm at the upper right, passing through the dot
// where it turns neutral. Surfaces are equal-RGB greys, as in the apps.
// swiftlint:disable file_length - a script run with `swift <file>` has to be a single file
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An sRGB colour, each component from 0 to 1.
struct RGB {
    var r: CGFloat
    var g: CGFloat
    var b: CGFloat

    init(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) {
        self.r = r
        self.g = g
        self.b = b
    }
}

enum Shape { case fullBleed, macOS }

/// One appearance of the iOS icon: its file, its palette, and what the asset catalog calls the
/// appearance (nil for the default one).
struct IOSIcon {
    let name: String
    let palette: Palette
    let appearance: String?
}

/// A wide lockup: the mark on the left, the locus arc continuing across the whole banner like a
/// horizon, and the wordmark with its tagline beneath the arc. Drawn at 2× in points.
struct BannerLayout {
    var size: CGSize
    var markCentre: CGPoint
    /// The mark's size relative to the 1024-point icon.
    var markScale: CGFloat
    /// The arc passes through these points (Catmull-Rom); one of them is the mark's centre.
    var arcPoints: [CGPoint]
    var wordmarkOrigin: CGPoint
    var wordmarkSize: CGFloat
    var taglineLines: [String]
    var taglineSize: CGFloat
    var radius: CGFloat
}

/// Where the mark sits in an image, and the locus arc that runs behind it.
struct MarkPlacement {
    var centre: CGPoint
    /// The mark's size relative to the 1024-point icon.
    var scale: CGFloat
    var arc: CGPath
    var start: CGPoint
    var end: CGPoint
    /// How far from `start` to `end`, 0 to 1, the arc's gradient is neutral.
    var neutralAt: CGFloat
}

struct Palette {
    static let light = Self(
        backgroundTop: RGB(0.975, 0.975, 0.975),
        backgroundBottom: RGB(0.855, 0.855, 0.855),
        ink: RGB(0.086, 0.086, 0.086),
        cool: RGB(0.36, 0.53, 0.88),
        neutral: RGB(0.70, 0.70, 0.70),
        warm: RGB(0.93, 0.60, 0.29),
        opaque: true,
    )
    static let dark = Self(
        backgroundTop: RGB(0.20, 0.20, 0.20),
        backgroundBottom: RGB(0.075, 0.075, 0.075),
        ink: RGB(0.93, 0.93, 0.93),
        cool: RGB(0.47, 0.64, 0.96),
        neutral: RGB(0.45, 0.45, 0.45),
        warm: RGB(0.97, 0.69, 0.40),
        opaque: true,
    )
    /// iOS tints a greyscale icon itself; keep it monochrome and let the system colour it.
    static let tinted = Self(
        backgroundTop: RGB(0, 0, 0),
        backgroundBottom: RGB(0, 0, 0),
        ink: RGB(1, 1, 1),
        cool: RGB(0.42, 0.42, 0.42),
        neutral: RGB(0.42, 0.42, 0.42),
        warm: RGB(0.42, 0.42, 0.42),
        opaque: true,
    )

    var backgroundTop: RGB
    var backgroundBottom: RGB
    var ink: RGB
    var cool: RGB
    var neutral: RGB
    var warm: RGB
    var opaque: Bool
}

/// What CoreGraphics or ImageIO made, or the end of the script: they return nothing only for a bad
/// argument or when memory has run out, and there is nothing to draw with then.
func made<Value>(_ value: Value?, _ name: String) -> Value {
    guard let value else {
        fatalError("could not create \(name)")
    }
    return value
}

/// An 8-bit bitmap context in `space`; `name` says what it is for if it cannot be made.
func bitmap(width: Int, height: Int, space: CGColorSpace, alpha: CGImageAlphaInfo, _ name: String) -> CGContext {
    made(
        CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: alpha.rawValue,
        ),
        name,
    )
}

/// The background gradient, `colors` from `start` to `end`, inside the current clip.
func drawBackground(_ ctx: CGContext, _ colors: [CGColor], space: CGColorSpace, from start: CGPoint, to end: CGPoint) {
    let background = made(
        CGGradient(
            colorsSpace: space,
            colors: colors as CFArray,
            locations: [0, 1],
        ),
        "the background gradient",
    )
    ctx.drawLinearGradient(
        background,
        start: start,
        end: end,
        options: [],
    )
}

func render(size: Int, palette: Palette, shape: Shape) -> CGImage {
    let space = made(CGColorSpace(name: CGColorSpace.sRGB), "the sRGB colour space")
    let ctx = bitmap(
        width: size,
        height: size,
        space: space,
        alpha: palette.opaque && shape == .fullBleed ? .noneSkipLast : .premultipliedLast,
        "a \(size)-pixel bitmap",
    )
    let pixelsPerUnit = CGFloat(size) / 1_024
    ctx.scaleBy(x: pixelsPerUnit, y: pixelsPerUnit)
    ctx.interpolationQuality = .high
    func color(_ rgb: RGB, _ a: CGFloat = 1) -> CGColor {
        made(CGColor(colorSpace: space, components: [rgb.r, rgb.g, rgb.b, a]), "a colour")
    }

    // Body: full square for iOS (the system masks it), Big Sur grid tile with shadow for macOS.
    let body: CGRect
    let clip: CGPath
    switch shape {
    case .fullBleed:
        body = CGRect(x: 0, y: 0, width: 1_024, height: 1_024)
        clip = CGPath(rect: body, transform: nil)

    case .macOS:
        body = CGRect(x: 100, y: 100, width: 824, height: 824)
        clip = CGPath(roundedRect: body, cornerWidth: 185.4, cornerHeight: 185.4, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(RGB(0, 0, 0), 0.32))
        ctx.addPath(clip)
        ctx.setFillColor(color(palette.backgroundBottom))
        ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.addPath(clip)
    ctx.clip()
    drawBackground(
        ctx,
        [color(palette.backgroundTop), color(palette.backgroundBottom)],
        space: space,
        from: CGPoint(x: 512, y: body.maxY),
        to: CGPoint(x: 512, y: body.minY),
    )
    drawMark(ctx, iconMark(on: body), bounds: body, palette: palette, space: space)
    ctx.restoreGState()

    // A hairline edge keeps the light macOS tile from dissolving into a light Dock.
    if shape == .macOS {
        // The dark tile gets a light edge so it doesn't dissolve into a dark page.
        let edge: CGColor = palette.ink.r > 0.5 ? color(palette.ink, 0.14) : color(RGB(0, 0, 0), 0.10)
        ctx.addPath(clip)
        ctx.setStrokeColor(edge)
        ctx.setLineWidth(2)
        ctx.strokePath()
    }
    return made(ctx.makeImage(), "the icon's image")
}

/// The icon's mark, centred on the tile's body, with its locus arc from lower left to upper right.
func iconMark(on body: CGRect) -> MarkPlacement {
    // Mark geometry, scaled to the body so macOS and iOS read at the same visual weight.
    let markScale = body.width / 1_024
    let centre = CGPoint(x: body.midX, y: body.midY)
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: centre.x + (x - 512) * markScale, y: centre.y + (y - 512) * markScale)
    }

    // Locus arc: quadratic through the centre at t = 0.5, bulging upward like the Planckian locus in xy.
    let start = p(70, 250), end = p(960, 520)
    let control = CGPoint(x: 2 * centre.x - (start.x + end.x) / 2, y: 2 * centre.y - (start.y + end.y) / 2)
    let arc = CGMutablePath()
    arc.move(to: start)
    arc.addQuadCurve(to: end, control: control)
    return MarkPlacement(centre: centre, scale: markScale, arc: arc, start: start, end: end, neutralAt: 0.5)
}

/// The ring, the held dot, and a locus arc passing behind them with gaps around both.
/// Shared by the icons and the banner so the mark is drawn one way only.
func drawMark(_ ctx: CGContext, _ mark: MarkPlacement, bounds body: CGRect, palette: Palette, space: CGColorSpace) {
    let centre = mark.centre, scale = mark.scale, arc = mark.arc
    let start = mark.start, end = mark.end, neutralAt = mark.neutralAt
    func color(_ rgb: RGB, _ a: CGFloat = 1) -> CGColor {
        made(CGColor(colorSpace: space, components: [rgb.r, rgb.g, rgb.b, a]), "a colour")
    }
    // Gaps around the ring and the dot put the locus behind the mark, with the dot sitting on it.
    let ringRadius = 292 * scale, ringWidth = 60 * scale, dot = 104 * scale, gap = 22 * scale
    ctx.saveGState()
    let knockout = CGMutablePath()
    knockout.addRect(body)
    let outer = ringRadius + ringWidth / 2 + gap, inner = ringRadius - ringWidth / 2 - gap
    knockout.addEllipse(in: CGRect(x: centre.x - outer, y: centre.y - outer, width: outer * 2, height: outer * 2))
    knockout.addEllipse(in: CGRect(x: centre.x - inner, y: centre.y - inner, width: inner * 2, height: inner * 2))
    let around = dot + gap
    knockout.addEllipse(in: CGRect(x: centre.x - around, y: centre.y - around, width: around * 2, height: around * 2))
    ctx.addPath(knockout)
    ctx.clip(using: .evenOdd)
    ctx.addPath(arc)
    ctx.setLineWidth(26 * scale)
    ctx.setLineCap(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let locus = made(
        CGGradient(
            colorsSpace: space,
            colors: [color(palette.cool), color(palette.neutral), color(palette.warm)] as CFArray,
            locations: [0, neutralAt, 1],
        ),
        "the locus gradient",
    )
    // Extend past the ends so the round caps take the end colours instead of being cut flat.
    ctx.drawLinearGradient(locus, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()

    // Ring and held dot.
    ctx.setStrokeColor(color(palette.ink))
    ctx.setLineWidth(ringWidth)
    ctx.strokeEllipse(in: CGRect(
        x: centre.x - ringRadius,
        y: centre.y - ringRadius,
        width: ringRadius * 2,
        height: ringRadius * 2,
    ))
    ctx.setFillColor(color(palette.ink))
    ctx.fillEllipse(in: CGRect(x: centre.x - dot, y: centre.y - dot, width: dot * 2, height: dot * 2))
}

func write(_ image: CGImage, to url: URL) {
    guard
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else {
        fatalError("could not write \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        fatalError("could not write \(url.path)")
    }
}

func writeJSON(_ object: Any, to url: URL) {
    do {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url)
    } catch {
        fatalError("could not write \(url.path): \(error)")
    }
}

func makeDirectory(_ url: URL) {
    do {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    } catch {
        fatalError("could not create \(url.path): \(error)")
    }
}

func colorSet(_ name: String, in catalog: URL, light: RGB, dark: RGB) {
    let dir = catalog.appendingPathComponent("\(name).colorset")
    makeDirectory(dir)
    func entry(_ rgb: RGB, dark: Bool) -> [String: Any] {
        var fields: [String: Any] = [
            "idiom": "universal",
            "color": [
                "color-space": "srgb",
                "components": [
                    "red": String(format: "%.3f", rgb.r),
                    "green": String(format: "%.3f", rgb.g),
                    "blue": String(format: "%.3f", rgb.b),
                    "alpha": "1.000",
                ],
            ],
        ]
        if dark {
            fields["appearances"] = [["appearance": "luminosity", "value": "dark"]]
        }
        return fields
    }
    writeJSON(
        ["colors": [entry(light, dark: false), entry(dark, dark: true)], "info": ["author": "xcode", "version": 1]],
        to: dir.appendingPathComponent("Contents.json"),
    )
}

func catalog(_ path: String) -> URL {
    // Only the icon and colour sets below are rewritten; anything else in the catalog is left alone.
    let url = URL(fileURLWithPath: path)
    makeDirectory(url)
    writeJSON(["info": ["author": "xcode", "version": 1]], to: url.appendingPathComponent("Contents.json"))
    return url
}

let root = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? FileManager.default.currentDirectoryPath)
/// Accent tokens shared with Theme.swift / ProbeTheme.
let accentLight = RGB(0.12, 0.34, 0.66), accentDark = RGB(0.55, 0.71, 0.93)

// macOS: every size the Dock, Finder and Spotlight ask for.
let mac = catalog(root.appendingPathComponent("Apps/D65Mac/Assets.xcassets").path)
let macIcon = mac.appendingPathComponent("AppIcon.appiconset")

try? FileManager.default.removeItem(at: macIcon)
makeDirectory(macIcon)

var macImages: [[String: Any]] = []

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        write(render(size: points * scale, palette: .light, shape: .macOS), to: macIcon.appendingPathComponent(name))
        macImages.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}

writeJSON(
    ["images": macImages, "info": ["author": "xcode", "version": 1]],
    to: macIcon.appendingPathComponent("Contents.json"),
)
colorSet("AccentColor", in: mac, light: accentLight, dark: accentDark)

// iOS: one 1024 master per appearance; the system masks and scales it.
let ios = catalog(root.appendingPathComponent("Apps/D65Probe/Assets.xcassets").path)
let iosIcon = ios.appendingPathComponent("AppIcon.appiconset")

try? FileManager.default.removeItem(at: iosIcon)
makeDirectory(iosIcon)

var iosImages: [[String: Any]] = []

for icon in [
    IOSIcon(name: "icon.png", palette: .light, appearance: nil),
    IOSIcon(name: "icon-dark.png", palette: .dark, appearance: "dark"),
    IOSIcon(name: "icon-tinted.png", palette: .tinted, appearance: "tinted"),
] {
    write(render(size: 1_024, palette: icon.palette, shape: .fullBleed), to: iosIcon.appendingPathComponent(icon.name))
    var entry: [String: Any] = ["idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": icon.name]
    if let appearance = icon.appearance {
        entry["appearances"] = [["appearance": "luminosity", "value": appearance]]
    }
    iosImages.append(entry)
}

writeJSON(
    ["images": iosImages, "info": ["author": "xcode", "version": 1]],
    to: iosIcon.appendingPathComponent("Contents.json"),
)
colorSet("AccentColor", in: ios, light: accentLight, dark: accentDark)
// Launch matches the probe's first screen: system background, no logo flash.
colorSet("LaunchBackground", in: ios, light: RGB(1, 1, 1), dark: RGB(0, 0, 0))

/// README header: the macOS tile in both palettes, chosen by GitHub's theme through <picture>.
let readmeImages = root.appendingPathComponent("docs/images")

makeDirectory(readmeImages)
write(render(size: 512, palette: .light, shape: .macOS), to: readmeImages.appendingPathComponent("icon-light.png"))
write(render(size: 512, palette: .dark, shape: .macOS), to: readmeImages.appendingPathComponent("icon-dark.png"))

/// The banner's mark, with its arc through the layout's points.
func bannerMark(_ layout: BannerLayout) -> MarkPlacement {
    // Catmull-Rom through the arc points, as cubic segments.
    let pts = layout.arcPoints
    let arc = CGMutablePath()
    arc.move(to: pts[0])
    for index in 0 ..< (pts.count - 1) {
        let previous = pts[max(index - 1, 0)], current = pts[index], next = pts[index + 1]
        let afterNext = pts[min(index + 2, pts.count - 1)]
        arc.addCurve(
            to: next,
            control1: CGPoint(x: current.x + (next.x - previous.x) / 6, y: current.y + (next.y - previous.y) / 6),
            control2: CGPoint(x: next.x - (afterNext.x - current.x) / 6, y: next.y - (afterNext.y - current.y) / 6),
        )
    }
    guard let start = pts.first, let end = pts.last else {
        fatalError("a banner needs arc points")
    }
    let neutralAt = (layout.markCentre.x - start.x) / (end.x - start.x)
    return MarkPlacement(
        centre: layout.markCentre,
        scale: layout.markScale,
        arc: arc,
        start: start,
        end: end,
        neutralAt: neutralAt,
    )
}

/// Wordmark and tagline, in the system face.
func drawWordmark(_ ctx: CGContext, _ layout: BannerLayout, palette: Palette) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let ink = NSColor(srgbRed: palette.ink.r, green: palette.ink.g, blue: palette.ink.b, alpha: 1)
    let word = NSAttributedString(string: "D65", attributes: [
        .font: NSFont.systemFont(ofSize: layout.wordmarkSize, weight: .heavy),
        .foregroundColor: ink, .kern: -layout.wordmarkSize * 0.02,
    ])
    word.draw(at: layout.wordmarkOrigin)
    var y = layout.wordmarkOrigin.y - layout.taglineSize * 1.15
    for line in layout.taglineLines {
        NSAttributedString(string: line, attributes: [
            .font: NSFont.systemFont(ofSize: layout.taglineSize, weight: .medium),
            .foregroundColor: ink.withAlphaComponent(0.62),
        ]).draw(at: CGPoint(x: layout.wordmarkOrigin.x + 4, y: y))
        y -= layout.taglineSize * 1.35
    }
    NSGraphicsContext.restoreGraphicsState()
}

func banner(_ layout: BannerLayout, palette: Palette) -> CGImage {
    let scale: CGFloat = 2
    let space = made(CGColorSpace(name: CGColorSpace.sRGB), "the sRGB colour space")
    let ctx = bitmap(
        width: Int(layout.size.width * scale),
        height: Int(layout.size.height * scale),
        space: space,
        alpha: .premultipliedLast,
        "the banner's bitmap",
    )
    ctx.scaleBy(x: scale, y: scale)
    func color(_ rgb: RGB, _ a: CGFloat = 1) -> CGColor {
        made(CGColor(colorSpace: space, components: [rgb.r, rgb.g, rgb.b, a]), "a colour")
    }
    let body = CGRect(origin: .zero, size: layout.size)
    let clip = CGPath(
        roundedRect: body.insetBy(dx: 1, dy: 1),
        cornerWidth: layout.radius,
        cornerHeight: layout.radius,
        transform: nil,
    )
    ctx.saveGState()
    ctx.addPath(clip)
    ctx.clip()
    drawBackground(
        ctx,
        [color(palette.backgroundTop), color(palette.backgroundBottom)],
        space: space,
        from: CGPoint(x: 0, y: body.maxY),
        to: CGPoint(x: 0, y: body.minY),
    )
    drawMark(ctx, bannerMark(layout), bounds: body, palette: palette, space: space)
    drawWordmark(ctx, layout, palette: palette)
    ctx.restoreGState()

    // Rounded banners get the tiles' hairline edge; the square social preview is cropped by GitHub.
    if layout.radius > 0 {
        let edge: CGColor = palette.ink.r > 0.5 ? color(palette.ink, 0.14) : color(RGB(0, 0, 0), 0.10)
        ctx.addPath(clip)
        ctx.setStrokeColor(edge)
        ctx.setLineWidth(1)
        ctx.strokePath()
    }
    return made(ctx.makeImage(), "the banner's image")
}

let tagline = ["White-point balance for external displays,", "measured with an iPhone."]
let readmeBanner = BannerLayout(
    size: CGSize(width: 1_280, height: 400),
    markCentre: CGPoint(x: 250, y: 200),
    markScale: 0.40,
    arcPoints: [CGPoint(x: -30, y: 40), CGPoint(x: 250, y: 200), CGPoint(x: 700, y: 345), CGPoint(x: 1_320, y: 368)],
    wordmarkOrigin: CGPoint(x: 470, y: 142),
    wordmarkSize: 128,
    taglineLines: tagline,
    taglineSize: 28,
    radius: 24,
)
/// GitHub's social preview is 1280×640.
let socialPreview = BannerLayout(
    size: CGSize(width: 1_280, height: 640),
    markCentre: CGPoint(x: 300, y: 300),
    markScale: 0.52,
    arcPoints: [CGPoint(x: -30, y: 90), CGPoint(x: 300, y: 300), CGPoint(x: 760, y: 470), CGPoint(x: 1_320, y: 515)],
    wordmarkOrigin: CGPoint(x: 590, y: 250),
    wordmarkSize: 168,
    taglineLines: tagline,
    taglineSize: 34,
    radius: 0,
)

write(banner(readmeBanner, palette: .light), to: readmeImages.appendingPathComponent("banner-light.png"))
write(banner(readmeBanner, palette: .dark), to: readmeImages.appendingPathComponent("banner-dark.png"))
write(banner(socialPreview, palette: .light), to: readmeImages.appendingPathComponent("social-preview.png"))

// A side-by-side preview for review, not shipped.
if let previewPath = CommandLine.arguments.dropFirst(2).first {
    let space = made(CGColorSpace(name: CGColorSpace.sRGB), "the sRGB colour space")
    let ctx = bitmap(width: 2_200, height: 820, space: space, alpha: .premultipliedLast, "the preview's bitmap")
    ctx.setFillColor(made(CGColor(colorSpace: space, components: [0.5, 0.5, 0.5, 1]), "the preview's grey"))
    ctx.fill(CGRect(x: 0, y: 0, width: 2_200, height: 820))
    let tiles: [(CGImage, CGRect)] = [
        (render(size: 700, palette: .light, shape: .macOS), CGRect(x: 40, y: 60, width: 700, height: 700)),
        (render(size: 512, palette: .light, shape: .fullBleed), CGRect(x: 800, y: 154, width: 512, height: 512)),
        (render(size: 512, palette: .dark, shape: .fullBleed), CGRect(x: 1_352, y: 154, width: 512, height: 512)),
        (render(size: 64, palette: .light, shape: .macOS), CGRect(x: 1_920, y: 400, width: 64, height: 64)),
        (render(size: 32, palette: .light, shape: .macOS), CGRect(x: 2_010, y: 416, width: 32, height: 32)),
        (render(size: 16, palette: .light, shape: .macOS), CGRect(x: 2_070, y: 424, width: 16, height: 16)),
    ]
    for (index, (image, rect)) in tiles.enumerated() {
        if index == 1 || index == 2 {
            // iOS mask preview: continuous-corner approximation at 22.37 % radius.
            ctx.saveGState()
            ctx.addPath(CGPath(
                roundedRect: rect,
                cornerWidth: rect.width * 0.2237,
                cornerHeight: rect.width * 0.2237,
                transform: nil,
            ))
            ctx.clip()
            ctx.draw(image, in: rect)
            ctx.restoreGState()
        } else {
            ctx.draw(image, in: rect)
        }
    }
    write(made(ctx.makeImage(), "the preview's image"), to: URL(fileURLWithPath: previewPath))
}

print("icons written")
