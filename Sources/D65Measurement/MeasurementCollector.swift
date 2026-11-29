import D65Core
import Foundation

public struct MeasurementRequest: Codable, Hashable, Sendable {
    public let sessionID: UUID
    public let patchID: UUID
    public let phase: String
    public let startedAt: Date
    public let settlingSeconds: Double
    public let samplingSeconds: Double

    public init(
        sessionID: UUID,
        phase: String,
        startedAt: Date,
        settlingSeconds: Double,
        samplingSeconds: Double,
        patchID: UUID = UUID(),
    ) {
        self.sessionID = sessionID
        self.patchID = patchID
        self.phase = phase
        self.startedAt = startedAt
        self.settlingSeconds = settlingSeconds
        self.samplingSeconds = samplingSeconds
    }
}

public struct TaggedMeasurement: Codable, Hashable, Sendable {
    public let sessionID: UUID
    public let patchID: UUID
    public let sample: MeasurementSample
    /// Receiver-local timestamp: filtering does not depend on synchronized phone/Mac clocks.
    public let receivedAt: Date

    public init(sessionID: UUID, patchID: UUID, sample: MeasurementSample, receivedAt: Date) {
        self.sessionID = sessionID
        self.patchID = patchID
        self.sample = sample
        self.receivedAt = receivedAt
    }
}

public struct PatchMeasurement: Codable, Sendable {
    public let request: MeasurementRequest
    public let samples: [MeasurementSample]
    public let mean: XYZ
    public let standardError: XYZ
    public let rejectedCount: Int

    public func subtracting(_ ambient: XYZ) -> XYZ {
        XYZ(x: max(0, mean.x - ambient.x), y: max(0, mean.y - ambient.y), z: max(0, mean.z - ambient.z))
    }
}

/// Validates one sampling window. Black patches allow zero lux/XYZ for ambient subtraction.
public struct MeasurementCollector: Sendable {
    public let minimumCount: Int

    public init(minimumCount: Int = 3) {
        self.minimumCount = max(2, minimumCount)
    }

    public func collect(_ input: [TaggedMeasurement], for request: MeasurementRequest) throws -> PatchMeasurement {
        let start = request.startedAt.addingTimeInterval(request.settlingSeconds)
        let end = start.addingTimeInterval(request.samplingSeconds)
        let usable = input.filter { tagged in
            let sample = tagged.sample
            return tagged.sessionID == request.sessionID && tagged.patchID == request.patchID
                && tagged.receivedAt >= start && tagged.receivedAt <= end
                && [sample.xyz.x, sample.xyz.y, sample.xyz.z, sample.lux].allSatisfy { $0.isFinite && $0 >= 0 }
                && sample.lux <= 20_000
        }
        .map(\.sample)
        guard usable.count >= minimumCount else {
            throw MeasurementError.insufficientSamples(have: usable.count, need: minimumCount)
        }
        let luminances = usable.map(\.xyz.y).sorted()
        let medianY = luminances[luminances.count / 2]
        let tolerance = max(0.5, medianY * 0.35)
        var kept = usable.filter { abs($0.xyz.y - medianY) <= tolerance }
        // For emitted patches also reject chromaticity outliers. Near-black xy is undefined/noisy.
        if medianY > 2 {
            let sortedX = kept.compactMap { $0.chromaticity?.x }.sorted()
            let sortedY = kept.compactMap { $0.chromaticity?.y }.sorted()
            if !sortedX.isEmpty, !sortedY.isEmpty {
                let x = sortedX[sortedX.count / 2], y = sortedY[sortedY.count / 2]
                kept = kept.filter { sample in
                    guard let chromaticity = sample.chromaticity else {
                        return false
                    }
                    return hypot(chromaticity.x - x, chromaticity.y - y) <= 0.02
                }
            }
        }
        guard kept.count >= minimumCount else {
            throw MeasurementError.noConsensus
        }
        let keptCount = Double(kept.count)
        func stats(_ values: [Double]) -> (Double, Double) {
            let mean = values.reduce(0, +) / keptCount
            let variance = values.reduce(0) { $0 + pow($1 - mean, 2) } / (keptCount - 1)
            return (mean, sqrt(variance / keptCount))
        }
        let x = stats(kept.map(\.xyz.x)), y = stats(kept.map(\.xyz.y)), z = stats(kept.map(\.xyz.z))
        return PatchMeasurement(
            request: request,
            samples: kept,
            mean: XYZ(x: x.0, y: y.0, z: z.0),
            standardError: XYZ(x: x.1, y: y.1, z: z.1),
            rejectedCount: input.count - kept.count,
        )
    }
}
