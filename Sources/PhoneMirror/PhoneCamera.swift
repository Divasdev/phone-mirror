import Foundation

/// The phone's camera in a Mac window, and recording it as a video. Needs Android 12 or newer.
///
/// It is a window like the app windows (PhoneWindows.swift), not a webcam: other apps such as Zoom
/// don't see it. Android shows its green camera dot on the phone the whole time. The microphone is
/// used only while recording, and never played on the Mac (that would whistle).
struct CameraShot: Equatable {
    enum Facing: String { case back, front }
    var facing: Facing
    /// Record into this file (an .mp4 the app named, in the folder for recordings).
    var recordTo: URL?
    var quality = CameraQuality.fullHD
    /// 60, or nil for what the camera does by itself.
    var rate: Int?
    var position = CameraPosition.sideways
    /// Left and right swapped in the window, like in a mirror. A video is always recorded the right way round.
    var mirrored = false

    var title: String { facing == .back ? "Back Camera" : "Front Camera" }

    /// The microphone can be recorded from Android 11 on, so wherever the camera works it does too.
    func arguments(alwaysOnTop: Bool) -> [String] {
        var result = ["--video-source=camera", "--camera-facing=\(facing.rawValue)", "--max-size=\(Int(quality.size.width))", "--camera-ar=16:9"]
        if rate == 60 { result.append("--camera-fps=60") }
        let angle = position.angle(front: facing == .front)
        // scrcpy flips first and turns afterwards, so a flipped picture is turned the other way.
        if mirrored { result.append("--display-orientation=flip\((360 - angle) % 360)") }
        else if angle != 0 { result.append("--display-orientation=\(angle)") }
        if recordTo != nil, angle != 0 { result.append("--record-orientation=\(angle)") }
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
        if recording, capture.countdown.isRunning { return capture.countdown.cancel() }
        guard !isBusy, cameraWindow == nil else { return }
        guard !capture.webcam.isOn else {
            return show(FriendlyError(title: "The phone’s camera is in use.", advice: "Stop the webcam first. A phone lends its camera to one program at a time."))
        }
        let delay = recording ? capture.recordingDelay : 0
        guard delay > 0 || capture.camera.rate == 60 else { return openCamera(facing, recording: recording, rate: nil) }
        Task {
            if delay > 0, await !capture.countdown.run(delay, for: "Recording") { return }
            var rate: Int?
            if capture.camera.rate == 60, let adb, let phone = currentPhone {
                busyMessage = "Opening \(CameraShot(facing: facing).title)…"
                rate = await capture.camera.rate(front: facing == .front, serial: phone.serial, scrcpy: scrcpyURL, adb: adb)
                busyMessage = nil
            }
            guard !isBusy, cameraWindow == nil else { return }
            openCamera(facing, recording: recording, rate: rate)
        }
    }

    private func openCamera(_ facing: CameraShot.Facing, recording: Bool, rate: Int?) {
        let choices = capture.camera
        var shot = CameraShot(facing: facing, quality: choices.quality, rate: rate, position: choices.position, mirrored: choices.mirrored)
        if recording {
            shot.recordTo = capture.newFile(.camera)?.url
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
