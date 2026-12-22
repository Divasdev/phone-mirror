import Foundation
import Testing
@testable import PhoneMirror

@Test func anAppWindowGetsItsOwnDisplayAndNothingElse() {
    let chat = PhoneApp(name: "Chat", package: "com.example.chat", builtIn: false)
    let usb = PhoneWindowOptions.app(chat, shape: .phone, realKeyboard: false, audio: true, overWiFi: false, alwaysOnTop: false)
    #expect(usb.contains("--new-display=1080x2160/420"))
    #expect(usb.contains("--start-app=com.example.chat"))
    #expect(usb.contains("--display-ime-policy=local"))
    // The phone's own screen is left alone: never darkened, locked or recorded by an app window.
    for option in ["--turn-screen-off", "--power-off-on-close", "--no-audio", "--no-mouse-hover"] {
        #expect(!usb.contains(option))
    }
    let wifi = PhoneWindowOptions.app(chat, shape: .tablet, realKeyboard: true, audio: false, overWiFi: true, alwaysOnTop: true)
    #expect(wifi.contains("--new-display=1920x1200/240"))
    for option in ["--no-audio", "--no-mouse-hover", "--always-on-top", "--keyboard=uhid"] { #expect(wifi.contains(option)) }

    let bad = PhoneApp(name: "Bad", package: "com.example;reboot", builtIn: false)
    #expect(PhoneWindowOptions.app(bad, shape: .phone, realKeyboard: false, audio: false, overWiFi: false, alwaysOnTop: false).isEmpty)
}

@Test func aWindowTitleFromThePhoneIsCleaned() {
    #expect(PhoneWindowOptions.title("Chat") == "--window-title=Chat")
    #expect(PhoneWindowOptions.title("A\nB\u{202E}C") == "--window-title=A B C")
    #expect(PhoneWindowOptions.title("  ") == "--window-title=Phone App")
}

@Test func aFailedAppWindowSaysWhatToDo() {
    let window = PhoneWindow(content: .app(PhoneApp(name: "Chat", package: "com.example.chat", builtIn: false)), serial: "A")
    #expect(FriendlyError.fromPhoneWindow(window, exitCode: 1, output: "New virtual display is not supported").advice.contains("Android 10"))
    #expect(FriendlyError.fromPhoneWindow(window, exitCode: 2, output: "").title.contains("lost the connection"))
    #expect(FriendlyError.fromPhoneWindow(window, exitCode: 1, output: "").advice.contains("in the mirror"))
}

/// The engine inside the app must know every option an app window uses (needs ./release.sh).
@Test func theBuiltInScrcpyKnowsTheWindowOptions() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let scrcpy = root.appendingPathComponent("Vendor/engine/scrcpy")
    guard FileManager.default.isExecutableFile(atPath: scrcpy.path) else { return }
    let help = await ProcessRunner.run(scrcpy, ["--help"], environment: [:], outputLimit: 256 * 1024).combinedOutput
    let app = PhoneApp(name: "Chat", package: "com.example.chat", builtIn: false)
    for option in PhoneWindowOptions.app(app, shape: .phone, realKeyboard: true, gamepad: true, audio: false, overWiFi: true, alwaysOnTop: true)
        + CameraShot(facing: .back, recordTo: URL(fileURLWithPath: "/a.mp4")).arguments(alwaysOnTop: true) {
        let name = String(option.prefix { $0 != "=" })
        #expect(help.contains(name), "scrcpy doesn't know \(name)")
    }
}

@MainActor
@Test func pinnedAppsAreRememberedAndLimited() throws {
    let suite = "favorite-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults, shareOptions: { nil })
    let apps = (1...6).map { PhoneApp(name: "App \($0)", package: "com.example.app\($0)", builtIn: false) }
    for app in apps { state.toggleFavorite(app) }
    #expect(state.favorites == Array(apps.prefix(AppState.maxFavorites)))
    state.toggleFavorite(apps[0])
    #expect(AppState(defaults: defaults).favorites == Array(apps[1...4]))
    // Edited settings can't smuggle in something the phone's shell would read.
    defaults.set([["name": "X", "package": "com.example;reboot"], ["name": "Y"], ["name": "Z", "package": "com.example.z"]], forKey: "favoriteApps")
    #expect(AppState(defaults: defaults).favorites.map(\.name) == ["Z"])
}

@MainActor
@Test func searchingFindsAppsByName() {
    let apps = ["Café", "Maps", "Music"].map { PhoneApp(name: $0, package: "com.example.x\($0.count)", builtIn: false) }
    #expect(AppsPage.matching("cafe", in: apps).map(\.name) == ["Café"])
    #expect(AppsPage.matching("  ", in: apps).count == 3)
    #expect(AppsPage.matching("m", in: apps).count >= 2)
    #expect((0..<8).contains(AppTile.colour("com.example.a")))
}

@Test func theCameraUsesTheMicrophoneOnlyWhileRecording() {
    let look = CameraShot(facing: .front).arguments(alwaysOnTop: false)
    #expect(look.contains("--video-source=camera") && look.contains("--camera-facing=front") && look.contains("--no-audio"))
    #expect(!look.contains { $0.hasPrefix("--record") })
    let file = URL(fileURLWithPath: "/Users/you/Movies/Phone Camera.mp4")
    let record = CameraShot(facing: .back, recordTo: file).arguments(alwaysOnTop: true)
    #expect(record.contains("--record=/Users/you/Movies/Phone Camera.mp4"))
    #expect(record.contains("--no-audio-playback") && !record.contains("--no-audio") && record.contains("--always-on-top"))
    let window = PhoneWindow(content: .camera(CameraShot(facing: .back, recordTo: file)), serial: "A")
    #expect(window.recording == file && window.title == "Back Camera")
    #expect(FriendlyError.fromPhoneWindow(window, exitCode: 1, output: "Camera mirroring is not supported").advice.contains("Android 12"))
}

@Test func aGameControllerIsPassedOnOnlyWhenAskedFor() {
    #expect(!MirrorOptions().arguments.contains { $0.hasPrefix("--gamepad") })
    #expect(MirrorOptions(gamepad: true).arguments.contains("--gamepad=uhid"))
    let game = PhoneApp(name: "Game", package: "com.example.game", builtIn: false)
    #expect(PhoneWindowOptions.app(game, shape: .phone, realKeyboard: false, gamepad: true, audio: true, overWiFi: false,
                                   alwaysOnTop: false).contains("--gamepad=uhid"))
}
