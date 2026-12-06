import Foundation
import SwiftUI

/// In-app debug log. Without a Mac we can't see Xcode's console,
/// so the app keeps its own log you can read and copy from the Debug Log screen.
@MainActor
final class AppLog: ObservableObject {
    static let shared = AppLog()

    @Published private(set) var lines: [String] = []

    private let maxLines = 1000
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    func add(_ message: String) {
        lines.append("\(formatter.string(from: Date()))  \(message)")
        if lines.count > maxLines {
            lines.removeFirst(lines.count - maxLines)
        }
    }

    func clear() {
        lines.removeAll()
    }

    var allText: String {
        lines.joined(separator: "\n")
    }
}

/// Log from anywhere (any thread).
func log(_ message: String) {
    Task { @MainActor in
        AppLog.shared.add(message)
    }
}
