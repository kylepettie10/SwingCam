import AudioToolbox
import Foundation

@MainActor
final class CameraViewModel: ObservableObject {
    @Published var phase: SwingDetector.Phase = .noGolfer
    @Published var config: CaptureConfig?
    @Published var cameraUnavailable = false
    @Published var permissionDenied = false
    @Published var pose: PoseSnapshot?
    @Published var isSaving = false
    @Published var savedCount = 0
    @Published var toast: String?

    let engine = CaptureEngine()
    private var toastTask: Task<Void, Never>?

    init() {
        engine.onConfigured = { [weak self] config in
            Task { @MainActor in
                self?.config = config
                self?.cameraUnavailable = (config == nil)
            }
        }
        engine.onPermissionDenied = { [weak self] in
            Task { @MainActor in self?.permissionDenied = true }
        }
        engine.onPhase = { [weak self] phase in
            Task { @MainActor in self?.phase = phase }
        }
        engine.onPose = { [weak self] pose in
            Task { @MainActor in
                if self?.pose != pose { self?.pose = pose }
            }
        }
        engine.onSaving = { [weak self] in
            Task { @MainActor in self?.isSaving = true }
        }
        engine.onClipSaved = { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.isSaving = false
                switch result {
                case .success(let seconds):
                    self.savedCount += 1
                    AudioServicesPlaySystemSound(1057) // short "tink" so you hear it from the tee
                    self.show(toast: "Swing saved to Photos (\(String(format: "%.1f", seconds))s)")
                case .failure(let error):
                    self.show(toast: "Couldn't save: \(error.localizedDescription)")
                }
            }
        }
    }

    func start(fps: Int) {
        engine.start(preferredFPS: fps)
    }

    func saveLast(seconds: Double) {
        engine.saveLast(seconds: seconds)
    }

    private func show(toast message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { toast = nil }
        }
    }
}
