import AVFoundation
import UIKit

extension Bundle {
    /// e.g. "0.1 (build 7)" — the build number comes from the GitHub Actions run number,
    /// so you can tell exactly which build is installed on your phone.
    var versionString: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (build \(build))"
    }
}

enum DeviceInfo {
    /// Hardware model identifier, e.g. "iPhone15,2".
    static var modelIdentifier: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    static var iOSVersion: String {
        UIDevice.current.systemVersion
    }

    /// For each target frame rate, the highest resolution the back camera can record at.
    /// Reading the camera's formats does not need camera permission.
    static func backCameraFrameRateReport() -> [String] {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            return ["No back camera found"]
        }

        return [60, 120, 240].map { fps in
            let matching = device.formats.filter { format in
                format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Double(fps) }
            }
            let best = matching
                .map { CMVideoFormatDescriptionGetDimensions($0.formatDescription) }
                .max { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }

            if let d = best {
                return "\(fps) fps: up to \(d.width)×\(d.height)"
            } else {
                return "\(fps) fps: not supported"
            }
        }
    }
}
