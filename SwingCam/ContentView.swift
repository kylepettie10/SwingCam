import AVFoundation
import SwiftUI

/// Main screen: live camera, detector status, and hands-free swing saving.
struct ContentView: View {
    @StateObject private var model = CameraViewModel()
    @AppStorage("preferredFPS") private var preferredFPS = 240
    // The cloud screenshot step launches the app with "-showSettings".
    @State private var showSettings = ProcessInfo.processInfo.arguments.contains("-showSettings")

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CameraPreview(session: model.engine.session)
                .ignoresSafeArea()

            PoseOverlay(pose: model.pose, videoSize: portraitVideoSize)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                statusPill
                if let hint = hintText {
                    Text(hint)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .padding(10)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(.white)
                }
                Spacer()
                if let toast = model.toast {
                    Text(toast)
                        .font(.headline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.green.opacity(0.9), in: Capsule())
                        .foregroundStyle(.white)
                        .transition(.opacity)
                }
                bottomBar
            }
            .padding()
        }
        .animation(.easeInOut(duration: 0.2), value: model.toast)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            model.start(fps: preferredFPS)
        }
        .onChange(of: preferredFPS) { newValue in
            model.start(fps: newValue)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(preferredFPS: $preferredFPS, config: model.config)
        }
    }

    // MARK: - Pieces

    private var portraitVideoSize: CGSize {
        guard let c = model.config else { return CGSize(width: 1080, height: 1920) }
        return CGSize(width: CGFloat(c.height), height: CGFloat(c.width))
    }

    private var statusPill: some View {
        HStack(spacing: 8) {
            Circle().fill(statusColor).frame(width: 12, height: 12)
            Text(statusText).font(.headline)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.black.opacity(0.6), in: Capsule())
        .foregroundStyle(.white)
    }

    private var statusText: String {
        if model.permissionDenied { return "Camera access needed" }
        if model.cameraUnavailable { return "No camera" }
        if model.isSaving && model.phase != .saving { return "Saving clip…" }
        switch model.phase {
        case .noGolfer: return "Looking for golfer"
        case .settling: return "Get set at address"
        case .ready: return "Ready — swing away"
        case .swinging: return "Swing starting…"
        case .saving: return "Saving swing…"
        }
    }

    private var statusColor: Color {
        if model.permissionDenied || model.cameraUnavailable { return .red }
        switch model.phase {
        case .noGolfer: return .gray
        case .settling: return .orange
        case .ready: return .green
        case .swinging, .saving: return .blue
        }
    }

    private var hintText: String? {
        if model.permissionDenied { return "Allow camera access in Settings → SwingCam." }
        if model.cameraUnavailable { return "No camera found (expected in the Simulator)." }
        if model.phase == .noGolfer { return "Prop the phone up so your whole body is in the frame." }
        return nil
    }

    private var bottomBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if let c = model.config {
                    Text("\(c.fps) fps · \(c.height)p").font(.subheadline.bold())
                } else {
                    Text("— fps").font(.subheadline.bold())
                }
                Text("Saved: \(model.savedCount)").font(.caption)
            }
            .foregroundStyle(.white)

            Spacer()

            Button {
                model.saveLast(seconds: 5)
            } label: {
                Label("Save last 5s", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.config == nil)

            Spacer()

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .padding(8)
            }
        }
        .padding(12)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
    }
}

// MARK: - Camera preview

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}

// MARK: - Pose overlay

/// Green dot = hands, white line = shoulder height. Hands rising above the line
/// after leaving address is what counts as a swing.
struct PoseOverlay: View {
    let pose: PoseSnapshot?
    let videoSize: CGSize

    var body: some View {
        GeometryReader { geo in
            if let pose {
                let hands = map(pose.hands, in: geo.size)
                let shoulders = map(pose.shoulders, in: geo.size)
                ZStack {
                    Path { p in
                        p.move(to: CGPoint(x: shoulders.x - 90, y: shoulders.y))
                        p.addLine(to: CGPoint(x: shoulders.x + 90, y: shoulders.y))
                    }
                    .stroke(.white.opacity(0.8), style: StrokeStyle(lineWidth: 3, dash: [8, 6]))

                    Circle()
                        .fill(.green)
                        .frame(width: 24, height: 24)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .position(hands)
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// Maps a normalized portrait point to screen space for an aspect-fill preview.
    private func map(_ p: CGPoint, in size: CGSize) -> CGPoint {
        let scale = max(size.width / videoSize.width, size.height / videoSize.height)
        let w = videoSize.width * scale
        let h = videoSize.height * scale
        return CGPoint(x: (size.width - w) / 2 + p.x * w,
                       y: (size.height - h) / 2 + p.y * h)
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Binding var preferredFPS: Int
    let config: CaptureConfig?
    @Environment(\.dismiss) private var dismiss
    @State private var cameraReport: [String] = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Frame rate", selection: $preferredFPS) {
                        Text("60").tag(60)
                        Text("120").tag(120)
                        Text("240").tag(240)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Frame rate (fps)")
                } footer: {
                    Text("240 fps needs bright light — great outdoors, can look dark indoors. Try 120 inside.")
                }

                Section("How it works") {
                    Text("1. Prop the phone so your whole body is in frame.")
                    Text("2. Stand still at address until the status turns green.")
                    Text("3. Swing. When your hands rise above your shoulders, the swing is saved to Photos automatically.")
                    Text("Short chips that don't bring the hands above the shoulders won't trigger. Use \"Save last 5s\" for those.")
                }
                .font(.callout)

                Section("This iPhone") {
                    LabeledContent("Version", value: Bundle.main.versionString)
                    LabeledContent("Device", value: DeviceInfo.modelIdentifier)
                    LabeledContent("iOS", value: DeviceInfo.iOSVersion)
                    if let c = config {
                        LabeledContent("Recording", value: "\(c.fps) fps, \(c.width)×\(c.height)")
                    }
                    ForEach(cameraReport, id: \.self) { Text($0).font(.caption) }
                }

                Section {
                    NavigationLink("Debug Log") { LogView() }
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                if cameraReport.isEmpty { cameraReport = DeviceInfo.backCameraFrameRateReport() }
            }
        }
    }
}

// MARK: - Debug log

struct LogView: View {
    @ObservedObject private var appLog = AppLog.shared

    var body: some View {
        ScrollView {
            Text(appLog.lines.isEmpty ? "(log is empty)" : appLog.allText)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Debug Log")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Copy") {
                    UIPasteboard.general.string = appLog.allText
                }
                Button("Clear", role: .destructive) {
                    appLog.clear()
                }
            }
        }
    }
}
