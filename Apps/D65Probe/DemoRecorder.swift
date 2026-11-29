#if DEBUG
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Encodes on its own queue. A frame is written once the next different one arrives, so its delay
/// covers every identical frame in between.
private final class GIFEncoder: @unchecked Sendable {
    /// The latest distinct frame, held until the next one fixes its delay.
    private struct Frame {
        let image: CGImage
        let bytes: Data
        let time: Double
    }

    private let queue = DispatchQueue(label: "demo-recorder")
    private let url: URL
    private let destination: CGImageDestination
    private var pending: Frame?
    private var written = 0

    init?(url: URL) {
        try? FileManager.default.removeItem(at: url)
        guard let gifFile = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.gif.identifier as CFString,
            100_000,
            nil,
        ) else {
            return nil
        }
        CGImageDestinationSetProperties(
            gifFile,
            [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary,
        )
        self.url = url
        destination = gifFile
    }

    func add(_ image: CGImage, at time: Double) {
        queue.async { [self] in
            let bytes = image.dataProvider?.data as Data? ?? Data()
            if let pending, pending.bytes == bytes {
                return
            }
            flush(until: time)
            pending = Frame(image: image, bytes: bytes, time: time)
        }
    }

    func finish(at time: Double) {
        queue.async { [self] in
            flush(until: time)
            let saved = CGImageDestinationFinalize(destination)
            print("[record] \(saved ? "saved" : "failed") \(written) frames to \(url.lastPathComponent)")
        }
    }

    private func flush(until time: Double) {
        guard let pending else {
            return
        }
        let delay = max(0.02, time - pending.time)
        CGImageDestinationAddImage(
            destination,
            pending.image,
            [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delay,
                    kCGImagePropertyGIFUnclampedDelayTime: delay,
                ],
            ] as CFDictionary,
        )
        written += 1
        self.pending = nil
    }
}

/// Debug-only: records the app's own window to Documents/<name>.gif for the README
/// (`-record <seconds> <name>`), so no Mac-side screen-capture permission is needed.
@MainActor
final class DemoRecorder {
    private static var current: DemoRecorder?

    private let encoder: GIFEncoder
    private let width: CGFloat, interval: Double, duration: Double
    private var link: CADisplayLink?
    private var started = 0.0, lastFrame = 0.0

    private init(encoder: GIFEncoder, width: CGFloat, interval: Double, duration: Double) {
        self.encoder = encoder
        self.width = width
        self.interval = interval
        self.duration = duration
        started = CACurrentMediaTime()
        let displayLink = CADisplayLink(target: self, selector: #selector(tick))
        displayLink.add(to: .main, forMode: .common)
        link = displayLink
    }

    static func start(seconds: Double, name: String, width: CGFloat, fps: Double) {
        let url = URL.documentsDirectory.appending(path: "\(name).gif")
        guard let gifEncoder = GIFEncoder(url: url) else {
            return
        }
        current = DemoRecorder(encoder: gifEncoder, width: width, interval: 1 / fps, duration: seconds)
    }

    @objc
    private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if now - started >= duration {
            link.invalidate()
            self.link = nil
            encoder.finish(at: now)
            Self.current = nil
            return
        }
        guard
            now - lastFrame >= interval * 0.95,
            let window = UIApplication.shared
                .connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)
        else {
            return
        }
        lastFrame = now
        let format = UIGraphicsImageRendererFormat()
        format.scale = width / window.bounds.width
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        if let cgImage = image.cgImage {
            encoder.add(cgImage, at: now)
        }
    }
}
#endif
