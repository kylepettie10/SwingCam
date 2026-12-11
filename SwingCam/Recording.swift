import AVFoundation
import CoreMedia
import Photos
import VideoToolbox

// MARK: - Encoder

/// Compresses camera frames to HEVC (or H.264) in real time, so 8 seconds of
/// 240 fps video fits comfortably in memory.
final class FrameEncoder {
    private var session: VTCompressionSession?
    private let onEncoded: (CMSampleBuffer) -> Void

    init(onEncoded: @escaping (CMSampleBuffer) -> Void) {
        self.onEncoded = onEncoded
    }

    deinit { invalidate() }

    enum EncoderError: Error { case create(OSStatus) }

    func setUp(width: Int32, height: Int32, fps: Int) throws {
        invalidate()

        var created: VTCompressionSession?
        var codec = kCMVideoCodecType_HEVC
        var status = VTCompressionSessionCreate(
            allocator: nil, width: width, height: height, codecType: codec,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        if status != noErr {
            codec = kCMVideoCodecType_H264
            status = VTCompressionSessionCreate(
                allocator: nil, width: width, height: height, codecType: codec,
                encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
                outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        }
        guard status == noErr, let s = created else { throw EncoderError.create(status) }

        let bitsPerPixel = codec == kCMVideoCodecType_HEVC ? 0.07 : 0.1
        let bitrate = Int(Double(width) * Double(height) * Double(fps) * bitsPerPixel)

        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        // A keyframe every 0.25 s, so clips can start close to the exact moment we want.
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: max(fps / 4, 1) as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 0.25 as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        VTCompressionSessionPrepareToEncodeFrames(s)

        session = s
        log("Encoder: \(codec == kCMVideoCodecType_HEVC ? "HEVC" : "H.264") \(width)×\(height) @ \(fps) fps, \(bitrate / 1_000_000) Mbps")
    }

    func encode(_ sampleBuffer: CMSampleBuffer) {
        guard let s = session, let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        VTCompressionSessionEncodeFrame(
            s,
            imageBuffer: imageBuffer,
            presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
            duration: CMSampleBufferGetDuration(sampleBuffer),
            frameProperties: nil,
            infoFlagsOut: nil
        ) { [weak self] status, _, encoded in
            guard status == noErr, let encoded else { return }
            self?.onEncoded(encoded)
        }
    }

    func invalidate() {
        if let s = session {
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
        }
        session = nil
    }
}

// MARK: - Rolling buffer

extension CMSampleBuffer {
    var ptsSeconds: Double { CMSampleBufferGetPresentationTimeStamp(self).seconds }

    var isKeyframe: Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(self, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else { return true }
        return !((first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
    }
}

/// Keeps the last few seconds of encoded video. Thread-safe.
final class EncodedFrameBuffer {
    private var frames: [CMSampleBuffer] = []
    private let lock = NSLock()
    private let maxSeconds: Double

    init(maxSeconds: Double) {
        self.maxSeconds = maxSeconds
    }

    func append(_ sample: CMSampleBuffer) {
        lock.lock()
        defer { lock.unlock() }
        frames.append(sample)
        let newest = sample.ptsSeconds
        let firstToKeep = frames.firstIndex { newest - $0.ptsSeconds <= maxSeconds } ?? 0
        if firstToKeep > 0 { frames.removeFirst(firstToKeep) }
    }

    func clear() {
        lock.lock()
        frames.removeAll()
        lock.unlock()
    }

    /// Frames from the last keyframe at or before `start` through `end`.
    func frames(from start: Double, to end: Double) -> [CMSampleBuffer] {
        lock.lock()
        let snapshot = frames
        lock.unlock()

        guard var startIndex = snapshot.firstIndex(where: { $0.ptsSeconds >= start }) else { return [] }
        while startIndex > 0 && !snapshot[startIndex].isKeyframe { startIndex -= 1 }
        if !snapshot[startIndex].isKeyframe {
            guard let k = snapshot[startIndex...].firstIndex(where: { $0.isKeyframe }) else { return [] }
            startIndex = k
        }
        return snapshot[startIndex...].filter { $0.ptsSeconds <= end }
    }
}

// MARK: - Writing a clip

enum ClipWriter {
    enum WriteError: LocalizedError {
        case noFrames, appendFailed, failed(String)
        var errorDescription: String? {
            switch self {
            case .noFrames: return "No frames to write"
            case .appendFailed: return "Could not write video frames"
            case .failed(let why): return why
            }
        }
    }

    /// Writes already-encoded frames to a .mov without re-encoding. Returns the clip length in seconds.
    static func write(_ frames: [CMSampleBuffer], to url: URL) async throws -> Double {
        guard let first = frames.first, let last = frames.last,
              let format = CMSampleBufferGetFormatDescription(first) else { throw WriteError.noFrames }

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = false
        input.transform = CGAffineTransform(rotationAngle: .pi / 2) // camera sensor is landscape; phone is portrait
        writer.add(input)

        guard writer.startWriting() else {
            throw WriteError.failed(writer.error?.localizedDescription ?? "Could not start writing")
        }
        let startTime = CMSampleBufferGetPresentationTimeStamp(first)
        writer.startSession(atSourceTime: startTime)

        for frame in frames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            if !input.append(frame) {
                throw writer.error ?? WriteError.appendFailed
            }
        }

        // Give the last frame a proper duration.
        let lastTime = CMSampleBufferGetPresentationTimeStamp(last)
        var frameDuration = CMTime(value: 1, timescale: 240)
        if frames.count > 1 {
            let previous = CMSampleBufferGetPresentationTimeStamp(frames[frames.count - 2])
            frameDuration = CMTimeSubtract(lastTime, previous)
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTimeAdd(lastTime, frameDuration))
        await writer.finishWriting()

        guard writer.status == .completed else {
            throw WriteError.failed(writer.error?.localizedDescription ?? "Writing did not complete")
        }
        return CMTimeSubtract(CMTimeAdd(lastTime, frameDuration), startTime).seconds
    }
}

// MARK: - Photos

enum PhotoSaver {
    enum PhotoError: LocalizedError {
        case notAllowed
        var errorDescription: String? { "SwingCam isn't allowed to save to Photos (check Settings → SwingCam → Photos)" }
    }

    static func requestAccess() {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            log("Photos permission: \(status == .authorized || status == .limited ? "allowed" : "not allowed")")
        }
    }

    static func save(videoAt url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw PhotoError.notAllowed }
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = true
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: options)
        }
    }
}
