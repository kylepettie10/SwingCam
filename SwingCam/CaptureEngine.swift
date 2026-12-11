import AVFoundation
import CoreMedia

struct CaptureConfig: Equatable {
    var fps: Int
    /// Sensor (landscape) dimensions, e.g. 1920×1080. Portrait video is height×width.
    var width: Int32
    var height: Int32
}

/// Runs the camera, feeds every frame to the encoder (rolling buffer) and some
/// frames to the swing detector, and saves clips when a swing is detected.
/// All callbacks arrive on background queues.
final class CaptureEngine: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()

    var onConfigured: ((CaptureConfig?) -> Void)?
    var onPermissionDenied: (() -> Void)?
    var onPhase: ((SwingDetector.Phase) -> Void)?
    var onPose: ((PoseSnapshot?) -> Void)?
    var onSaving: (() -> Void)?
    var onClipSaved: ((Result<Double, Error>) -> Void)?

    private let sessionQueue = DispatchQueue(label: "swingcam.session")
    private let videoQueue = DispatchQueue(label: "swingcam.video", qos: .userInteractive)
    private let detectorQueue = DispatchQueue(label: "swingcam.detector", qos: .userInitiated)
    private let saveQueue = DispatchQueue(label: "swingcam.save", qos: .utility)

    private let output = AVCaptureVideoDataOutput()
    private let frameBuffer = EncodedFrameBuffer(maxSeconds: 8)
    private lazy var encoder = FrameEncoder { [weak self] sample in
        self?.frameBuffer.append(sample)
    }
    private let detector = SwingDetector()

    // videoQueue-only state
    private var fps = 30
    private var frameCount = 0
    private var detectEvery = 1
    private var detectorBusy = false
    private var latestTime: Double = 0
    private var droppedFrames = 0
    private var needsEncoderSetup = true

    /// Seconds kept before the takeaway and after the top of the backswing.
    static let preRoll = 1.0
    static let postRoll = 2.0

    override init() {
        super.init()
        detector.onPhaseChange = { [weak self] phase in self?.onPhase?(phase) }
        detector.onPose = { [weak self] pose in self?.onPose?(pose) }
        detector.onSwing = { [weak self] takeaway, top in
            guard let self else { return }
            self.videoQueue.async {
                self.saveClip(from: takeaway - Self.preRoll, to: top + Self.postRoll, reason: "swing")
            }
        }
    }

    // MARK: - Start / stop

    func start(preferredFPS: Int) {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            log("No back camera available (this is normal in the Simulator)")
            onConfigured?(nil)
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            sessionQueue.async { self.configure(device: device, preferredFPS: preferredFPS) }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted {
                    self.sessionQueue.async { self.configure(device: device, preferredFPS: preferredFPS) }
                } else {
                    log("Camera permission denied")
                    self.onPermissionDenied?()
                }
            }
        default:
            log("Camera permission denied")
            onPermissionDenied?()
        }
    }

    func stop() {
        sessionQueue.async { self.session.stopRunning() }
    }

    /// Manual save of the last few seconds (for testing).
    func saveLast(seconds: Double) {
        videoQueue.async {
            let end = self.latestTime
            self.saveClip(from: end - seconds, to: end, reason: "manual")
        }
    }

    private func configure(device: AVCaptureDevice, preferredFPS: Int) {
        guard let picked = FormatPicker.best(for: device, preferredFPS: preferredFPS) else {
            log("No usable camera format found")
            onConfigured?(nil)
            return
        }
        let (format, fps) = picked

        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        session.sessionPreset = .inputPriority

        if session.inputs.isEmpty {
            do {
                let input = try AVCaptureDeviceInput(device: device)
                if session.canAddInput(input) { session.addInput(input) }
            } catch {
                log("Camera input error: \(error.localizedDescription)")
                session.commitConfiguration()
                onConfigured?(nil)
                return
            }
        }

        if session.outputs.isEmpty {
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(output) { session.addOutput(output) }
        }

        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            let frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
            device.activeVideoMinFrameDuration = frameDuration
            device.activeVideoMaxFrameDuration = frameDuration
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            device.unlockForConfiguration()
        } catch {
            log("Could not set camera format: \(error.localizedDescription)")
        }

        session.commitConfiguration()

        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let config = CaptureConfig(fps: fps, width: dims.width, height: dims.height)

        videoQueue.sync {
            self.fps = fps
            self.detectEvery = max(1, fps / 30) // run body tracking ~30 times a second
            self.frameCount = 0
            self.droppedFrames = 0
            self.needsEncoderSetup = true
        }
        frameBuffer.clear()

        session.startRunning()
        log("Camera running: \(fps) fps at \(dims.width)×\(dims.height)")
        onConfigured?(config)
        PhotoSaver.requestAccess() // ask now, so the first swing doesn't wait on a prompt
    }

    // MARK: - Frames

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        if needsEncoderSetup {
            needsEncoderSetup = false
            do {
                try encoder.setUp(width: Int32(CVPixelBufferGetWidth(pixelBuffer)),
                                  height: Int32(CVPixelBufferGetHeight(pixelBuffer)),
                                  fps: fps)
            } catch {
                log("Encoder setup failed: \(error)")
            }
        }

        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        latestTime = time
        encoder.encode(sampleBuffer)

        frameCount += 1
        if frameCount % detectEvery == 0 && !detectorBusy {
            detectorBusy = true
            detectorQueue.async { [weak self] in
                guard let self else { return }
                self.detector.process(pixelBuffer, time: time)
                self.videoQueue.async { self.detectorBusy = false }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        droppedFrames += 1
        if droppedFrames == 1 || droppedFrames % 240 == 0 {
            log("Dropped camera frames so far: \(droppedFrames)")
        }
    }

    // MARK: - Saving

    /// Called on videoQueue. Waits until the clip's end has been recorded, then saves it.
    private func saveClip(from start: Double, to end: Double, reason: String) {
        onSaving?()
        let wait = max(0, end - latestTime) + 0.3
        log("Saving \(reason) clip (\(String(format: "%.1f", end - start))s) in \(String(format: "%.1f", wait))s")

        saveQueue.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            let frames = self.frameBuffer.frames(from: start, to: end)
            guard frames.count > 10 else {
                log("Not enough frames to save (\(frames.count))")
                self.onClipSaved?(.failure(SaveError.notEnoughFrames))
                return
            }

            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("swing-\(UUID().uuidString).mov")
            let done = DispatchSemaphore(value: 0)
            Task {
                do {
                    let duration = try await ClipWriter.write(frames, to: url)
                    try await PhotoSaver.save(videoAt: url)
                    log("Saved \(frames.count) frames (\(String(format: "%.1f", duration))s) to Photos")
                    self.onClipSaved?(.success(duration))
                } catch {
                    log("Save failed: \(error.localizedDescription)")
                    try? FileManager.default.removeItem(at: url)
                    self.onClipSaved?(.failure(error))
                }
                done.signal()
            }
            done.wait() // one save at a time
        }
    }

    enum SaveError: LocalizedError {
        case notEnoughFrames
        var errorDescription: String? { "Not enough video recorded yet" }
    }
}

enum FormatPicker {
    /// Highest frame rate tier (240 → 120 → 60) not above `preferredFPS`,
    /// at the largest 16:9 resolution up to 1080p.
    static func best(for device: AVCaptureDevice, preferredFPS: Int) -> (AVCaptureDevice.Format, Int)? {
        let candidates = device.formats.filter { format in
            let desc = format.formatDescription
            let dims = CMVideoFormatDescriptionGetDimensions(desc)
            let ratio = Double(dims.width) / Double(max(dims.height, 1))
            return CMFormatDescriptionGetMediaSubType(desc) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                && dims.width <= 1920
                && abs(ratio - 16.0 / 9.0) < 0.02
        }

        func area(_ f: AVCaptureDevice.Format) -> Int {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return Int(d.width) * Int(d.height)
        }

        for fps in [240, 120, 60, 30] where fps <= max(preferredFPS, 30) {
            let matching = candidates.filter { format in
                format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Double(fps) - 0.5 }
            }
            if let best = matching.max(by: { area($0) < area($1) }) {
                return (best, fps)
            }
        }
        return nil
    }
}
