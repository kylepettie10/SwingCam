import SwiftUI

/// Milestone 0: proves the Windows → GitHub → Sideloadly pipeline works,
/// and reports what frame rates this iPhone's camera supports.
enum Screen: Hashable {
    case log
}

struct ContentView: View {
    @State private var cameraReport: [String] = []
    @State private var path: [Screen] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section("Status") {
                    Label("Build pipeline works!", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    LabeledContent("Version", value: Bundle.main.versionString)
                    LabeledContent("iOS", value: DeviceInfo.iOSVersion)
                    LabeledContent("Device", value: DeviceInfo.modelIdentifier)
                }

                Section("Back camera slow-motion support") {
                    ForEach(cameraReport, id: \.self) { line in
                        Text(line)
                    }
                }

                Section {
                    NavigationLink("Debug Log", value: Screen.log)
                }
            }
            .navigationTitle("SwingCam")
            .navigationDestination(for: Screen.self) { screen in
                switch screen {
                case .log: LogView()
                }
            }
        }
        .onAppear {
            guard cameraReport.isEmpty else { return }
            // The cloud screenshot step launches the app with "-showLog"
            // to capture the Debug Log screen.
            if ProcessInfo.processInfo.arguments.contains("-showLog") {
                path = [.log]
            }
            log("Device \(DeviceInfo.modelIdentifier), iOS \(DeviceInfo.iOSVersion)")
            cameraReport = DeviceInfo.backCameraFrameRateReport()
            cameraReport.forEach { log("Camera: \($0)") }
        }
    }
}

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
