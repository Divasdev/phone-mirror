import Foundation

/// Extra windows next to the mirror: one phone app in its own Mac window (or, see
/// PhoneCamera.swift, the phone's camera). Each window is its own scrcpy process, so closing one
/// never touches the mirror or another window.
///
/// An app window shows a new "virtual display" that Android creates for it. The phone's own screen
/// carries on with whatever it was showing. Needs Android 10 or newer, and not every app agrees to
/// run on a second display: that is the app's or the phone's choice.
struct PhoneWindow: Identifiable, Equatable {
    enum Content: Equatable {
        case app(PhoneApp)
        case camera(CameraShot)
    }

    let id: UUID
    let content: Content
    let serial: String
    let startedAt: Date

    init(id: UUID = UUID(), content: Content, serial: String, startedAt: Date = Date()) {
        self.id = id
        self.content = content
        self.serial = serial
        self.startedAt = startedAt
    }

    var title: String {
        switch content {
        case .app(let app):     return app.name
        case .camera(let shot): return shot.title
        }
    }

    /// The video this window is being recorded into, if any.
    var recording: URL? {
        if case .camera(let shot) = content { return shot.recordTo }
        return nil
    }
}

/// The shape of the display an app gets for itself.
enum AppWindowShape: String, CaseIterable, Identifiable {
    case phone, tablet
    var id: Self { self }

    var title: String { self == .phone ? "Phone" : "Tablet" }

    /// Width x height / density. "Phone" is about as wide as a normal phone screen (411 dp);
    /// "Tablet" is wide enough for apps to switch to their large-screen layout.
    var display: String { self == .phone ? "1080x2160/420" : "1920x1200/240" }
    /// The window's height on the Mac, in points; the width follows from the shape.
    var windowHeight: Int { self == .phone ? 760 : 680 }
}

enum PhoneWindowOptions {
    /// scrcpy options for an app in its own window.
    /// - audio: only one window can usefully play the phone's sound, so the caller decides.
    static func app(_ app: PhoneApp, shape: AppWindowShape, realKeyboard: Bool, gamepad: Bool = false, audio: Bool,
                    overWiFi: Bool, alwaysOnTop: Bool) -> [String] {
        guard Validation.isSafePackageName(app.package) else { return [] }
        var result = ["--new-display=\(shape.display)", "--start-app=\(app.package)",
                      // The phone's on-screen keyboard belongs to this window, not to the phone's screen.
                      "--display-ime-policy=local",
                      // Android stops drawing when the phone dozes off, and the window would stand still.
                      "--keep-active",
                      "--window-height=\(shape.windowHeight)"]
        if realKeyboard { result.append("--keyboard=uhid") }
        if gamepad { result.append("--gamepad=uhid") }
        if !audio { result.append("--no-audio") }
        if overWiFi { result.append("--no-mouse-hover") }
        if alwaysOnTop { result.append("--always-on-top") }
        return result
    }

    /// The window's name. It comes from the phone (an app's own name), so it is cleaned first.
    static func title(_ text: String) -> String {
        "--window-title=" + QuickShareInbound.cleanLabel(text, fallback: "Phone App")
    }
}

extension AppState {
    /// Every window is one more video the phone has to encode; phones manage only a few at once.
    static let maxPhoneWindows = 4

    /// Opens a phone app in its own Mac window. A second click on the same app doesn't open it twice.
    func openInWindow(_ app: PhoneApp) {
        guard Validation.isSafePackageName(app.package), !isBusy else { return }
        guard !phoneWindows.contains(where: { $0.content == .app(app) }) else { return }
        openPhoneWindow(.app(app), opening: app.name) { [self] phone, soundIsFree in
            PhoneWindowOptions.app(app, shape: appWindowShape, realKeyboard: realKeyboard, gamepad: gamepad,
                                   audio: audio && soundIsFree, overWiFi: phone.connection == .wifi,
                                   alwaysOnTop: alwaysOnTop)
        }
    }

    /// Starts one extra window.
    /// - options: the scrcpy options for its content, once the phone is known.
    func openPhoneWindow(_ content: PhoneWindow.Content, opening name: String,
                         options: @escaping (_ phone: Device, _ soundIsFree: Bool) -> [String]) {
        guard phoneWindows.count < Self.maxPhoneWindows else {
            return show(FriendlyError(title: "That’s \(Self.maxPhoneWindows) phone windows already.",
                                      advice: "Each window is another video for your phone to send. Close one first, then open “\(name)”."))
        }
        busyMessage = "Opening \(name)…"
        Task {
            defer { busyMessage = nil }
            guard let adb, let scrcpyURL else { return show(.toolsMissing) }
            devices = await adb.devices()
            guard let phone = currentPhone, phone.isReady else {
                let waiting = devices.contains { $0.state == "unauthorized" }
                return show(waiting ? .unauthorized() : .phoneNotFound())
            }
            var arguments = MirrorOptions.connection(serial: phone.serial) + [PhoneWindowOptions.title(name)]
            if case .app = content { // the camera has a picture size of its own
                arguments += await streamSettings(for: phone).scrcpyArguments(hardwareEncoder: nil, safeMode: true)
            }
            arguments += options(phone, !isMirroring && phoneWindows.isEmpty)

            let window = PhoneWindow(content: content, serial: phone.serial)
            let runner = ScrcpyRunner()
            do {
                try runner.start(executable: scrcpyURL, arguments: arguments, environment: adb.environment,
                                 onLine: { [weak self] line in
                                     guard window.recording != nil, PhoneRecording.hasBegun(line) else { return }
                                     DispatchQueue.main.async { MainActor.assumeIsolated { self?.capture.cameraClock.run() } }
                                 },
                                 onExit: { [self] code, output, byUser in
                                     phoneWindowEnded(window, exitCode: code, output: output, stoppedByUser: byUser)
                                 })
            } catch {
                return show(FriendlyError(title: "Couldn’t open “\(name)”.",
                                          advice: "Try again. If it keeps happening, download Phone Mirror again.",
                                          details: error.localizedDescription))
            }
            phoneWindowRunners[window.id] = runner
            phoneWindows.append(window)
            SupportCard.shared.close() // it would sit in front of the new window
            lastError = nil
            usage.record(.mirrored)
        }
    }

    private func phoneWindowEnded(_ window: PhoneWindow, exitCode: Int32, output: String, stoppedByUser: Bool) {
        phoneWindowRunners[window.id] = nil
        phoneWindows.removeAll { $0.id == window.id }
        if let file = window.recording { keepRecording(file) }
        guard !stoppedByUser, exitCode != 0 else {
            if Date().timeIntervalSince(window.startedAt) >= 30 { somethingWorked() }
            return
        }
        show(.fromPhoneWindow(window, exitCode: exitCode, output: output))
    }

    func closePhoneWindow(_ id: UUID) {
        let recording = phoneWindows.first { $0.id == id }?.recording != nil
        phoneWindowRunners[id]?.stop(grace: recording ? 15 : 3) // time to finish the video file
    }

    func closeAllPhoneWindows() {
        for window in phoneWindows { closePhoneWindow(window.id) }
    }
}

extension FriendlyError {
    /// scrcpy's own message, turned into what the person can do about it.
    static func fromPhoneWindow(_ window: PhoneWindow, exitCode: Int32, output: String) -> FriendlyError {
        if case .camera = window.content {
            if output.contains("Camera mirroring is not supported") {
                return FriendlyError(title: "Your phone can’t share its camera.",
                                     advice: "This needs Android 12 or newer.", details: output)
            }
            if exitCode != 2 {
                return FriendlyError(title: "Couldn’t open the phone’s camera.",
                                     advice: "Unlock the phone, close other apps that use the camera, then try again.",
                                     details: output)
            }
        }
        if output.contains("virtual display is not supported") {
            return FriendlyError(title: "Your phone can’t open apps in their own window.",
                                 advice: "This needs Android 10 or newer. You can still open “\(window.title)” in the mirror.",
                                 details: output)
        }
        if exitCode == 2 {
            return FriendlyError(title: "“\(window.title)” lost the connection to your phone.",
                                 advice: "The cable was unplugged or Wi-Fi dropped. Reconnect the phone and open it again.",
                                 details: output)
        }
        return FriendlyError(title: "Couldn’t show “\(window.title)” in its own window.",
                             advice: "Unlock the phone and try again. Some apps and phones don’t allow a second display; open the app in the mirror instead.",
                             details: output)
    }
}
