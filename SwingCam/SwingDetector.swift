import CoreGraphics
import CoreVideo
import Vision

/// Body points for the on-screen overlay. Normalized 0–1, origin top-left, portrait.
struct PoseSnapshot: Equatable {
    var hands: CGPoint
    var shoulders: CGPoint
}

/// Watches the golfer with Apple's on-device body tracking and decides when a swing happened.
///
///  noGolfer → settling → ready (still at address) → swinging (hands left address)
///          → saving (hands rose above shoulders = real swing) → settling …
final class SwingDetector {
    enum Phase: String {
        case noGolfer, settling, ready, swinging, saving
    }

    var onPhaseChange: ((Phase) -> Void)?
    var onPose: ((PoseSnapshot?) -> Void)?
    /// (takeaway time, top-of-backswing time), in camera clock seconds.
    var onSwing: ((Double, Double) -> Void)?

    // Tunables (distances are fractions of the golfer's torso length)
    private let stillWindow = 0.5        // seconds hands must be still at address
    private let stillTolerance: CGFloat = 0.08
    private let takeawayDistance: CGFloat = 0.18
    private let aboveShoulderMargin: CGFloat = 0.05
    private let swingTimeout = 2.5       // takeaway must reach the top within this
    private let cooldown = 3.5           // ignore movement after a saved swing
    private let lostTimeout = 1.0        // golfer missing this long = reset

    private let request = VNDetectHumanBodyPoseRequest()
    private var aspect: CGFloat = 9.0 / 16.0 // portrait width / height, to measure real distances

    private var phase: Phase = .noGolfer {
        didSet {
            guard phase != oldValue else { return }
            log("Detector: \(phase.rawValue)")
            onPhaseChange?(phase)
        }
    }
    private var history: [(time: Double, hands: CGPoint)] = []
    private var lastSeen: Double = -100
    private var addressPoint: CGPoint?
    private var lastNearAddress: Double = 0
    private var takeawayTime: Double = 0
    private var cooldownUntil: Double = 0

    private struct Pose {
        var hands: CGPoint      // Vision coordinates: normalized, origin bottom-left
        var shoulders: CGPoint
        var torso: CGFloat
    }

    // MARK: - Per-frame

    func process(_ pixelBuffer: CVPixelBuffer, time: Double) {
        // Sensor buffers are landscape; the phone is held portrait.
        let w = CGFloat(CVPixelBufferGetWidth(pixelBuffer))
        let h = CGFloat(CVPixelBufferGetHeight(pixelBuffer))
        if w > 0 { aspect = h / w }

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .right, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return
        }
        let best = (request.results ?? []).max { $0.confidence < $1.confidence }
        update(pose: best.flatMap { self.extract($0) }, time: time)
    }

    private func extract(_ observation: VNHumanBodyPoseObservation) -> Pose? {
        guard let points = try? observation.recognizedPoints(.all) else { return nil }
        func point(_ name: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
            guard let p = points[name], p.confidence > 0.3 else { return nil }
            return p.location
        }
        let wrists = [point(.leftWrist), point(.rightWrist)].compactMap { $0 }
        let shoulders = [point(.leftShoulder), point(.rightShoulder)].compactMap { $0 }
        let hips = [point(.leftHip), point(.rightHip)].compactMap { $0 }
        guard !wrists.isEmpty, !shoulders.isEmpty, !hips.isEmpty else { return nil }

        let hands = average(wrists)
        let shoulderMid = average(shoulders)
        let torso = max(distance(shoulderMid, average(hips)), 0.05)
        return Pose(hands: hands, shoulders: shoulderMid, torso: torso)
    }

    private func update(pose: Pose?, time: Double) {
        onPose?(pose.map {
            PoseSnapshot(hands: CGPoint(x: $0.hands.x, y: 1 - $0.hands.y),
                         shoulders: CGPoint(x: $0.shoulders.x, y: 1 - $0.shoulders.y))
        })

        if phase == .saving {
            guard time >= cooldownUntil else { return }
            reset()
            phase = .settling
        }

        guard let pose else {
            if time - lastSeen > lostTimeout && phase != .noGolfer {
                reset()
                phase = .noGolfer
            }
            return
        }
        lastSeen = time

        history.append((time, pose.hands))
        history.removeAll { time - $0.time > stillWindow }
        let windowCovered = (history.first.map { time - $0.time } ?? 0) >= stillWindow * 0.8
        let spread = history.map { distance($0.hands, pose.hands) }.max() ?? 0
        let handsBelowShoulders = pose.hands.y < pose.shoulders.y
        let isStill = windowCovered && spread < stillTolerance * pose.torso && handsBelowShoulders

        switch phase {
        case .noGolfer, .settling:
            if isStill {
                addressPoint = pose.hands
                lastNearAddress = time
                phase = .ready
            } else {
                phase = .settling
            }

        case .ready:
            guard let address = addressPoint else { phase = .settling; return }
            let fromAddress = distance(pose.hands, address)
            if isStill {
                addressPoint = pose.hands // golfer re-settled (e.g. after a waggle)
                lastNearAddress = time
            } else if fromAddress < stillTolerance * pose.torso {
                lastNearAddress = time
            } else if fromAddress > takeawayDistance * pose.torso {
                takeawayTime = lastNearAddress
                phase = .swinging
            }

        case .swinging:
            if pose.hands.y > pose.shoulders.y + aboveShoulderMargin * pose.torso {
                log("Swing! takeaway → top took \(String(format: "%.2f", time - takeawayTime))s")
                cooldownUntil = time + cooldown
                phase = .saving
                onSwing?(takeawayTime, time)
            } else if time - takeawayTime > swingTimeout {
                log("Movement wasn't a full swing — waiting for address again")
                reset()
                phase = .settling
            }

        case .saving:
            break
        }
    }

    private func reset() {
        history.removeAll()
        addressPoint = nil
    }

    // MARK: - Geometry

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot((a.x - b.x) * aspect, a.y - b.y)
    }

    private func average(_ points: [CGPoint]) -> CGPoint {
        let n = CGFloat(points.count)
        return CGPoint(x: points.map(\.x).reduce(0, +) / n, y: points.map(\.y).reduce(0, +) / n)
    }
}
