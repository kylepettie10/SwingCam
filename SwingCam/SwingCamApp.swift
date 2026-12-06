import SwiftUI

@main
struct SwingCamApp: App {
    init() {
        log("App launched — version \(Bundle.main.versionString)")
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
