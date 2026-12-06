import SwiftUI

/// Milestone 0: proves the Windows → GitHub → Sideloadly pipeline works,
/// and reports what frame rates this iPhone's camera supports.
struct ContentView: View {
    @State private var cameraReport: [String] = []

    var body: some View {
        NavigationStack {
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
                    NavigationLink("Debug Log") {
                        LogView()
                    }
                }
            }
            .navigationTitle("SwingCam")
        }
        .onAppear {
            guard cameraReport.isEmpty else { return }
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
