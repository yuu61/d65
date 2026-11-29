import AVFoundation
import CoreVideo
import D65Measurement
import Foundation

/// Optional, explicit camera use. All published state and the colour-sampling gate live on main.
@MainActor
final class TrueDepthAlignmentAssist {
    var onReading: ((DepthAlignmentReading) -> Void)?

    private let capture = TrueDepthCapture()
    private var safety = AlignmentSamplingGate()
    private var generation = UUID()
    private var requested = false
    private var stopping = false
    private var timeout: Task<Void, Never>?

    var permitsColourSamples: Bool {
        safety.permitsColourSample(at: Date())
    }

    func start() {
        guard !requested, !stopping, permitsColourSamples else {
            return
        }
        let token = UUID()
        generation = token
        requested = true
        safety.begin()
        publish(.init(status: .starting, message: "Starting optional TrueDepth alignment…"))
        Task { [self] in
            await authorizeAndStartCapture(token: token)
        }
    }

    /// The ordinary stop: the camera goes off and the reading ends as finished.
    func stop() {
        stop(finalStatus: .finished, message: "Depth camera off. Use the outline and hold still for measurement.")
    }

    /// The rest of `start()`, in its task: asks for camera access if it hasn't been decided; then, if
    /// this request is still the current one, starts the capture and the 15-second timeout, or stops
    /// when access is refused.
    private func authorizeAndStartCapture(token: UUID) async {
        let allowed: Bool = switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            true

        case .notDetermined:
            await AVCaptureDevice.requestAccess(for: .video)

        default:
            false
        }
        guard requested, generation == token else {
            return
        }
        guard allowed else {
            stop(
                finalStatus: .unavailable,
                message: "Camera access is unavailable. Placement still works with the outline.",
            )
            return
        }
        capture.start { [weak self] reading in
            Task { @MainActor in
                guard let self, self.requested, self.generation == token else {
                    return
                }
                if reading.status == .unavailable {
                    self.stop(finalStatus: .unavailable, message: reading.message)
                } else {
                    self.publish(reading)
                    if let distance = reading.distanceMeters, distance <= 0.20 {
                        let message = "Depth camera off. Finish placement against the outline by contact."
                        self.stop(finalStatus: .finished, message: message)
                    }
                }
            }
        }
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            let message = "Depth assist timed out. Use the outline or retry before contact."
            self?.stop(finalStatus: .finished, message: message)
        }
    }

    /// Shutdown completion, not a UI state change, releases the colour-sampling gate.
    private func stop(finalStatus: DepthAlignmentReading.Status, message: String) {
        guard requested, !stopping else {
            return
        }
        requested = false
        stopping = true
        timeout?.cancel()
        timeout = nil
        let token = UUID()
        generation = token
        publish(.init(status: .stopping, message: "Stopping depth camera before colour sampling…"))
        capture.stop { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == token else {
                    return
                }
                self.safety.cameraDidStop(at: Date())
                self.publish(.init(status: .cooldown, message: "Depth camera off; letting the light sensor settle…"))
                try? await Task.sleep(for: .milliseconds(500))
                guard self.generation == token else {
                    return
                }
                self.stopping = false
                self.publish(.init(status: finalStatus, message: message))
            }
        }
    }

    private func publish(_ reading: DepthAlignmentReading) {
        onReading?(reading)
    }
}

/// Capture and depth-buffer access are confined to this serial queue. No RGB frames are retained.
private final class TrueDepthCapture: NSObject, AVCaptureDepthDataOutputDelegate, @unchecked Sendable {
    private enum CaptureError: Error { case unsupported }

    private let queue = DispatchQueue(label: "d65.truedepth", qos: .userInitiated)
    private let session = AVCaptureSession()
    private let output = AVCaptureDepthDataOutput()
    private var configured = false
    private var callback: (@Sendable (DepthAlignmentReading) -> Void)?
    private var lastFrame = Date.distantPast
    private var observers: [NSObjectProtocol] = []

    override init() {
        super.init()
        for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
            observers
                .append(NotificationCenter.default
                    .addObserver(forName: name, object: session, queue: nil) { [weak self] _ in
                        guard let self else {
                            return
                        }
                        queue.async {
                            self.callback?(.init(
                                status: .unavailable,
                                message: "Depth capture was interrupted. Continue with the outline.",
                            ))
                        }
                    })
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func start(_ callback: @escaping @Sendable (DepthAlignmentReading) -> Void) {
        queue.async { [self] in
            self.callback = callback
            do {
                if !configured {
                    try configure()
                }
                lastFrame = .distantPast
                session.startRunning()
                if !session.isRunning {
                    callback(.init(
                        status: .unavailable,
                        message: "TrueDepth could not start. Continue with the outline.",
                    ))
                }
            } catch {
                callback(.init(
                    status: .unavailable,
                    message: "TrueDepth is unavailable on this device. Continue with the outline.",
                ))
            }
        }
    }

    func stop(completion: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            callback = nil
            if session.isRunning {
                session.stopRunning()
            }
            completion()
        }
    }

    func depthDataOutput(
        _: AVCaptureDepthDataOutput,
        didOutput depthData: AVDepthData,
        timestamp _: CMTime,
        connection _: AVCaptureConnection,
    ) {
        guard callback != nil, Date().timeIntervalSince(lastFrame) >= 0.2 else {
            return
        }
        lastFrame = Date()
        guard
            depthData.depthDataAccuracy == .absolute, depthData.depthDataQuality == .high,
            let calibration = depthData.cameraCalibrationData
        else {
            callback?(.init(
                status: .noReliableDepth,
                message: "Depth confidence is low. Finish placement using the outline.",
            ))
            return
        }
        let depth = depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32).depthDataMap
        guard CVPixelBufferLockBaseAddress(depth, .readOnly) == kCVReturnSuccess else {
            return
        }
        defer { CVPixelBufferUnlockBaseAddress(depth, .readOnly) }
        let width = CVPixelBufferGetWidth(depth), height = CVPixelBufferGetHeight(depth)
        guard let base = CVPixelBufferGetBaseAddress(depth), width > 0, height > 0 else {
            return
        }
        let reference = calibration.intrinsicMatrixReferenceDimensions
        guard reference.width > 0, reference.height > 0 else {
            return
        }
        let matrix = calibration.intrinsicMatrix
        let scaleX = Double(width) / reference.width, scaleY = Double(height) / reference.height
        let intrinsics = DepthCameraIntrinsics(
            focalLengthX: Double(matrix[0][0]) * scaleX,
            focalLengthY: Double(matrix[1][1]) * scaleY,
            principalPointX: Double(matrix[2][0]) * scaleX,
            principalPointY: Double(matrix[2][1]) * scaleY,
        )
        var pixels: [DepthPixel] = []
        let rowBytes = CVPixelBufferGetBytesPerRow(depth)
        // Small central ROI reduces lens distortion; this remains an approximate, unrectified estimate.
        for y in stride(from: height * 35 / 100, to: height * 65 / 100, by: max(1, height / 60)) {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: Float.self)
            for x in stride(from: width * 35 / 100, to: width * 65 / 100, by: max(1, width / 60)) {
                pixels.append(.init(x: Double(x), y: Double(y), meters: Double(row[x])))
            }
        }
        callback?(DepthAlignmentEstimator.estimate(pixels, intrinsics: intrinsics))
    }

    func depthDataOutput(
        _: AVCaptureDepthDataOutput,
        didDrop _: AVDepthData,
        timestamp _: CMTime,
        connection _: AVCaptureConnection,
        reason _: AVCaptureOutput.DataDroppedReason,
    ) {
        guard Date().timeIntervalSince(lastFrame) >= 0.5 else {
            return
        }
        lastFrame = Date()
        callback?(.init(
            status: .noReliableDepth,
            message: "Depth frames unavailable. Finish placement using the outline.",
        ))
    }

    private func configure() throws {
        guard
            let device = AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front),
            let format = device.formats.first(where: { !$0.supportedDepthDataFormats.isEmpty }),
            let depthFormat = format.supportedDepthDataFormats
                .filter({ candidate in
                    let type = CMFormatDescriptionGetMediaSubType(candidate.formatDescription)
                    return type == kCVPixelFormatType_DepthFloat16 || type == kCVPixelFormatType_DepthFloat32
                })
                .max(by: { lhs, rhs in
                    CMVideoFormatDescriptionGetDimensions(lhs.formatDescription)
                        .width < CMVideoFormatDescriptionGetDimensions(rhs.formatDescription).width
                })
        else {
            throw CaptureError.unsupported
        }
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .inputPriority
        guard session.canAddInput(input) else {
            throw CaptureError.unsupported
        }
        session.addInput(input)
        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            device.activeDepthDataFormat = depthFormat
            if
                format.videoSupportedFrameRateRanges
                    .contains(where: { $0.minFrameRate <= 15 && $0.maxFrameRate >= 15 })
            {
                device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 15)
                device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 15)
            }
            device.unlockForConfiguration()
            guard session.canAddOutput(output) else {
                throw CaptureError.unsupported
            }
            session.addOutput(output)
            output.isFilteringEnabled = false // Do not treat interpolated/inpainted contact data as geometry.
            output.setDelegate(self, callbackQueue: queue)
            configured = true
        } catch {
            session.removeInput(input)
            throw error
        }
    }
}
