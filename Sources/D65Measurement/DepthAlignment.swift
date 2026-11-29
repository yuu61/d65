import Foundation

/// Advisory geometry, never a colour observer, screen identity, or contact detector.
public struct DepthAlignmentReading: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable {
        case starting = "starting"
        case estimate = "estimate"
        case noReliableDepth = "noReliableDepth"
        case stopping = "stopping"
        case cooldown = "cooldown"
        case finished = "finished"
        case unavailable = "unavailable"
    }

    public let status: Status
    public let distanceMeters: Double?
    public let tiltDegrees: Double?
    public let residualMeters: Double?
    public let message: String

    /// The infrared camera must be confirmed off before any colour samples are accepted.
    public var blocksColourSampling: Bool {
        switch status {
        case .finished, .unavailable:
            false

        default:
            true
        }
    }

    public var summary: String {
        if
            status == .estimate, let distanceMeters, let tiltDegrees,
            distanceMeters.isFinite, tiltDegrees.isFinite
        {
            return String(format: "TrueDepth estimate: %.0f cm · tilt %.0f°", distanceMeters * 100, tiltDegrees)
        }
        return message
    }

    public init(
        status: Status,
        message: String,
        distanceMeters: Double? = nil,
        tiltDegrees: Double? = nil,
        residualMeters: Double? = nil,
    ) {
        self.status = status
        self.distanceMeters = distanceMeters
        self.tiltDegrees = tiltDegrees
        self.residualMeters = residualMeters
        self.message = message
    }
}

public struct DepthCameraIntrinsics: Sendable {
    public let focalLengthX: Double, focalLengthY: Double, principalPointX: Double, principalPointY: Double

    public init(focalLengthX: Double, focalLengthY: Double, principalPointX: Double, principalPointY: Double) {
        self.focalLengthX = focalLengthX
        self.focalLengthY = focalLengthY
        self.principalPointX = principalPointX
        self.principalPointY = principalPointY
    }
}

public struct DepthPixel: Sendable {
    public let x: Double, y: Double, meters: Double

    public init(x: Double, y: Double, meters: Double) {
        self.x = x
        self.y = y
        self.meters = meters
    }
}

/// Retains the block through asynchronous capture shutdown and an ALS settling interval.
public struct AlignmentSamplingGate: Sendable {
    public private(set) var awaitingCameraStop = false

    private var resumeAt: Date?

    public init() {
        // Starts open: nothing blocks sampling until `begin()`.
    }

    public mutating func begin() {
        awaitingCameraStop = true
        resumeAt = nil
    }

    public mutating func cameraDidStop(at now: Date) {
        awaitingCameraStop = false
        resumeAt = now.addingTimeInterval(0.5)
    }

    public func permitsColourSample(at now: Date) -> Bool {
        guard !awaitingCameraStop else {
            return false
        }
        return resumeAt.map { now >= $0 } ?? true
    }
}

/// Plane fit over a central depth ROI. Heuristic quality gates are not a sensor-accuracy guarantee.
public enum DepthAlignmentEstimator {
    /// A plane fitted to surface points: where it crosses the optical axis (metres), its tilt away from
    /// facing the camera (degrees) and the RMS distance of the points from it (metres).
    private struct PlaneFit {
        let distance: Double
        let tilt: Double
        let residual: Double
    }

    /// Fits a plane to depth pixels and reports its distance along the camera's optical axis, its tilt
    /// away from facing the camera, and the RMS distance of the pixels from it.
    ///
    /// `pixels` are positions in the depth map with their depths, and `intrinsics` must be in that map's
    /// pixel units. The reading is `.noReliableDepth` unless at least 16 pixels, and 60 % of all of them,
    /// lie close to one flat surface 0.15–1.5 m away and tilted no more than 65°.
    public static func estimate(
        _ pixels: [DepthPixel],
        intrinsics camera: DepthCameraIntrinsics,
    ) -> DepthAlignmentReading {
        let unavailable = DepthAlignmentReading(
            status: .noReliableDepth,
            message: "No reliable flat-surface depth. Use the outline and finish by contact.",
        )
        let cameraValues = [camera.focalLengthX, camera.focalLengthY, camera.principalPointX, camera.principalPointY]
        guard
            cameraValues.allSatisfy(\.isFinite),
            camera.focalLengthX > 0, camera.focalLengthY > 0,
            pixels.count >= 16,
            let kept = surfacePixels(pixels), let fit = fitPlane(points(kept, camera: camera))
        else {
            return unavailable
        }
        let distance = fit.distance, tilt = fit.tilt, residual = fit.residual
        guard
            [distance, tilt, residual].allSatisfy(\.isFinite), (0.15 ... 1.5).contains(distance),
            tilt <= 65, residual <= max(0.003, distance * 0.01)
        else {
            return unavailable
        }
        return DepthAlignmentReading(
            status: .estimate,
            message: "Approximate surface geometry only; finish placement by contact.",
            distanceMeters: distance,
            tiltDegrees: tilt,
            residualMeters: residual,
        )
    }

    /// The pixels in the working window and near their median depth, or nil when fewer than 16 of
    /// them, or less than 60 % of all `pixels`, are left after either step.
    private static func surfacePixels(_ pixels: [DepthPixel]) -> [DepthPixel]? {
        // A chosen advisory working window, not a claim about the hardware's minimum range.
        let usable = pixels
            .filter { $0.x.isFinite && $0.y.isFinite && $0.meters.isFinite && (0.15 ... 1.5).contains($0.meters) }
        guard usable.count >= 16, Double(usable.count) / Double(pixels.count) >= 0.6 else {
            return nil
        }
        let sorted = usable.map(\.meters).sorted()
        let median = sorted[sorted.count / 2]
        let kept = usable.filter { abs($0.meters - median) <= max(0.03, median * 0.12) }
        guard kept.count >= 16, Double(kept.count) / Double(pixels.count) >= 0.6 else {
            return nil
        }
        return kept
    }

    /// Each pixel back-projected through the camera into a point in metres.
    private static func points(_ pixels: [DepthPixel], camera: DepthCameraIntrinsics) -> [SIMD3<Double>] {
        pixels.map { pixel in
            let x = (pixel.x - camera.principalPointX) / camera.focalLengthX * pixel.meters
            let y = (pixel.y - camera.principalPointY) / camera.focalLengthY * pixel.meters
            return SIMD3(x, y, pixel.meters)
        }
    }

    /// The least-squares plane z = a·x + b·y + c through `points`, or nil when the points don't
    /// spread enough across x and y to fix its slope.
    private static func fitPlane(_ points: [SIMD3<Double>]) -> PlaneFit? {
        let mean = points.reduce(SIMD3<Double>.zero, +) / Double(points.count)
        var sumXX = 0.0, sumXY = 0.0, sumYY = 0.0, sumXZ = 0.0, sumYZ = 0.0
        for point in points {
            let offset = point - mean
            sumXX += offset.x * offset.x
            sumXY += offset.x * offset.y
            sumYY += offset.y * offset.y
            sumXZ += offset.x * offset.z
            sumYZ += offset.y * offset.z
        }
        let determinant = sumXX * sumYY - sumXY * sumXY
        guard determinant.isFinite, determinant > 1e-12 else {
            return nil
        }
        let a = (sumXZ * sumYY - sumYZ * sumXY) / determinant
        let b = (sumYZ * sumXX - sumXZ * sumXY) / determinant
        let distance = mean.z - a * mean.x - b * mean.y // Intersection with the camera's optical axis.
        let normalLength = sqrt(1 + a * a + b * b)
        let tilt = atan(hypot(a, b)) * 180 / .pi
        let residual = sqrt(points.reduce(0) { sum, point in
            sum + pow((point.z - a * point.x - b * point.y - distance) / normalLength, 2)
        } / Double(points.count))
        return PlaneFit(distance: distance, tilt: tilt, residual: residual)
    }
}
