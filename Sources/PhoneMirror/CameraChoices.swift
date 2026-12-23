import SwiftUI

enum CameraQuality: String, CaseIterable, Identifiable {
    case hd, fullHD
    var id: Self { self }
    var title: String { self == .hd ? "HD (720p)" : "Full HD (1080p)" }
    var size: CGSize { self == .hd ? CGSize(width: 1280, height: 720) : CGSize(width: 1920, height: 1080) }
}

/// How the phone is held or put up. Its camera sits sideways in the phone, so a phone that stands upright sends a
/// picture that lies on its side.
enum CameraPosition: String, CaseIterable, Identifiable {
    case sideways, upright, otherSide, upsideDown
    var id: Self { self }
    var title: String {
        switch self {
        case .sideways:   return "Sideways"
        case .upright:    return "Upright"
        case .otherSide:  return "Sideways, other way"
        case .upsideDown: return "Upside down"
        }
    }
    /// Degrees clockwise that put the picture upright. The front camera is built in the other way round.
    func angle(front: Bool) -> Int {
        switch self {
        case .sideways:   return 0
        case .otherSide:  return 180
        case .upright:    return front ? 270 : 90
        case .upsideDown: return front ? 90 : 270
        }
    }
}

/// How the phone's camera is used, for its window and for the webcam.
@MainActor
final class CameraChoices: ObservableObject {
    @Published var quality: CameraQuality { didSet { save(quality.rawValue, "cameraQuality") } }
    /// 30 or 60 pictures a second.
    @Published var rate: Int { didSet { save(rate, "cameraRate") } }
    @Published var position: CameraPosition { didSet { save(position.rawValue, "cameraPosition") } }
    @Published var mirrored: Bool { didSet { save(mirrored, "cameraMirrored") } }
    // Only for the webcam:
    @Published var usesFront: Bool { didSet { save(usesFront, "webcamFront") } }
    @Published var fills: Bool { didSet { save(fills, "webcamFills") } }
    var onChange: () -> Void = {}

    private let defaults: UserDefaults
    /// What each phone's cameras can do, asked once per phone until the app quits.
    private var known: [String: PhoneCameras] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        quality = defaults.string(forKey: "cameraQuality").flatMap(CameraQuality.init) ?? .fullHD
        rate = defaults.integer(forKey: "cameraRate") == 60 ? 60 : 30
        position = defaults.string(forKey: "cameraPosition").flatMap(CameraPosition.init) ?? .sideways
        mirrored = defaults.bool(forKey: "cameraMirrored")
        usesFront = defaults.object(forKey: "webcamFront") as? Bool ?? true
        fills = defaults.object(forKey: "webcamFills") as? Bool ?? true
    }

    private func save(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
        onChange()
    }

    /// 60 pictures a second, if this phone's camera can do it at this size; otherwise 30.
    func rate(front: Bool, serial: String, scrcpy: URL?, adb: ADB) async -> Int {
        guard rate == 60 else { return 30 }
        if known[serial] == nil, let scrcpy {
            let result = await ProcessRunner.run(scrcpy, ["-s", serial, "--list-camera-sizes"], environment: adb.environment, timeout: 20, outputLimit: 256 * 1024)
            let cameras = PhoneCameras(result.combinedOutput)
            if !cameras.all.isEmpty { known[serial] = cameras }
        }
        return known[serial]?.allows(60, front: front) == true ? 60 : 30
    }
}

/// The phone's cameras, read from `scrcpy --list-camera-sizes`:
///   [server] INFO: List of cameras:
///       --camera-id=0    (back, 4000x3000, fps={15, 24, 30, 60}, zoom-range=[1, 8])
///           - 1920x1080
///         High speed capture (--camera-high-speed):
///           - 1280x720 (fps={120, 240})
struct PhoneCameras: Equatable {
    struct Camera: Equatable {
        let id: String
        let isFront: Bool
        let rates: [Int]
        var sizes: [String]
    }
    private(set) var all: [Camera] = []

    init(_ text: String) {
        var isHighSpeed = false
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.trimmingCharacters(in: .whitespaces)
            if let start = words.range(of: "--camera-id=") {
                let id = String(words[start.upperBound...].prefix { !$0.isWhitespace })
                guard let open = words.firstIndex(of: "("), !id.isEmpty else { continue }
                let about = words[words.index(after: open)...]
                var rates: [Int] = []
                if let from = about.range(of: "fps={"), let to = about[from.upperBound...].firstIndex(of: "}") {
                    rates = about[from.upperBound..<to].split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                }
                all.append(Camera(id: id, isFront: about.hasPrefix("front"), rates: rates, sizes: []))
                isHighSpeed = false
            } else if words.hasPrefix("High speed") {
                isHighSpeed = true
            } else if words.hasPrefix("- "), !isHighSpeed, !all.isEmpty {
                all[all.count - 1].sizes.append(String(words.dropFirst(2).prefix { !$0.isWhitespace }))
            }
        }
    }

    /// scrcpy takes the first camera that looks the right way.
    func allows(_ rate: Int, front: Bool) -> Bool { all.first { $0.isFront == front }?.rates.contains(rate) == true }
}
