import Foundation

/// The phone's camera in a Mac window, and recording it as a video. Needs Android 12 or newer.
///
/// It is a window like the app windows (PhoneWindows.swift), not a webcam: other apps such as Zoom
/// don't see it. Android shows its green camera dot on the phone the whole time. The microphone is
/// used only while recording, and never played on the Mac (that would whistle).
struct CameraShot: Equatable {
    enum Facing: String { case back, front }
    var facing: Facing
    /// Record into this file (an .mp4 the app named, in the Movies folder).
    var recordTo: URL?

    var title: String { facing == .back ? "Back Camera" : "Front Camera" }

    /// The microphone can be recorded from Android 11 on, so wherever the camera works it does too.
    func arguments(alwaysOnTop: Bool) -> [String] {
        var result = ["--video-source=camera", "--camera-facing=\(facing.rawValue)", "--max-size=1920", "--camera-ar=16:9"]
        if let path = recordTo?.path, path.hasPrefix("/"), path.hasSuffix(".mp4") {
            result += ["--record=\(path)", "--no-audio-playback"]
        } else {
            result.append("--no-audio")
        }
        if alwaysOnTop { result.append("--always-on-top") }
        return result
    }
}

extension AppState {
    /// The camera window that is open now (one at a time: a phone lends its camera to one program).
    var cameraWindow: PhoneWindow? {
        phoneWindows.first { if case .camera = $0.content { return true } else { return false } }
    }
    var cameraRecording: URL? {
        if case .camera(let shot)? = cameraWindow?.content { return shot.recordTo }
        return nil
    }

    func openCamera(_ facing: CameraShot.Facing, recording: Bool = false) {
        guard !isBusy, cameraWindow == nil else { return }
        var shot = CameraShot(facing: facing)
        if recording {
            shot.recordTo = Self.newCaptureFile(in: .moviesDirectory, prefix: "Phone Camera", ending: "mp4")
            guard shot.recordTo != nil else {
                return show(FriendlyError(title: "Couldn’t find your Movies folder.", advice: "Nothing was recorded."))
            }
        }
        let arguments = shot.arguments(alwaysOnTop: alwaysOnTop)
        openPhoneWindow(.camera(shot), opening: shot.title) { _, _ in arguments }
    }

    func closeCamera() {
        if let window = cameraWindow { closePhoneWindow(window.id) }
    }
}
