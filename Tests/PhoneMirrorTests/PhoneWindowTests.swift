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
    for option in PhoneWindowOptions.app(app, shape: .phone, realKeyboard: true, audio: false, overWiFi: true, alwaysOnTop: true) {
        let name = String(option.prefix { $0 != "=" })
        #expect(help.contains(name), "scrcpy doesn't know \(name)")
    }
}
